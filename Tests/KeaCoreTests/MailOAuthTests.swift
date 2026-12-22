import XCTest
@testable import KeaCore

/// A stand-in for the web: it keeps every request and hands back the answers it was given, in order.
final class MailOAuthStubHTTP: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(String, Int)]
    private var seen: [URLRequest] = []
    var failure: Error?

    init(_ answers: [(String, Int)] = []) { self.answers = answers }

    var requests: [URLRequest] { lock.withLock { seen } }

    var call: MailOAuth.HTTP {
        { [self] request in
            try lock.withLock {
                seen.append(request)
                if let failure { throw failure }
                guard !answers.isEmpty else { throw URLError(.badServerResponse) }
                let (body, status) = answers.removeFirst()
                return (Data(body.utf8), status)
            }
        }
    }

    /// The form fields of the request at `index`.
    func fields(_ index: Int = 0) -> [String: String] {
        let body = String(decoding: requests[index].httpBody ?? Data(), as: UTF8.self)
        var out: [String: String] = [:]
        for pair in body.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            out[String(parts[0]).removingPercentEncoding ?? ""] = parts.count > 1 ? String(parts[1]).removingPercentEncoding ?? "" : ""
        }
        return out
    }
}

final class MailOAuthTests: XCTestCase {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func query(_ url: URL) -> [String: String] {
        var out: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { out[item.name] = item.value }
        return out
    }

    func oauthError(file: StaticString = #filePath, line: UInt = #line, _ work: () async throws -> Void) async -> MailOAuthError? {
        do {
            try await work()
            XCTFail("nothing was thrown", file: file, line: line)
        } catch let error as MailOAuthError {
            return error
        } catch {
            XCTFail("threw \(error), not a MailOAuthError", file: file, line: line)
        }
        return nil
    }

    // MARK: - PKCE and state

    func testChallengeMatchesTheExampleInTheRules() {
        // The worked example in RFC 7636, appendix B.
        XCTAssertEqual(MailOAuth.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testVerifierAndStateAreFreshAndURLSafe() {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        var seen = Set<String>()
        for _ in 0..<50 {
            let verifier = MailOAuth.verifier()
            XCTAssertEqual(verifier.count, 43)
            XCTAssertTrue(verifier.unicodeScalars.allSatisfy(safe.contains))
            let state = MailOAuth.state()
            XCTAssertEqual(state.count, 32)
            XCTAssertTrue(state.unicodeScalars.allSatisfy(safe.contains))
            seen.insert(verifier)
            seen.insert(state)
        }
        XCTAssertEqual(seen.count, 100)
    }

    // MARK: - The sign-in page address

    func testGoogleAddress() {
        let oauth = MailOAuth(.google(clientID: "id-123.apps.googleusercontent.com", clientSecret: "shh"))
        let attempt = oauth.begin()
        let found = query(attempt.url)
        XCTAssertTrue(attempt.url.absoluteString.hasPrefix("https://accounts.google.com/o/oauth2/v2/auth?"))
        XCTAssertEqual(found["response_type"], "code")
        XCTAssertEqual(found["client_id"], "id-123.apps.googleusercontent.com")
        XCTAssertEqual(found["redirect_uri"], "http://127.0.0.1:53682")
        XCTAssertEqual(found["scope"], "https://mail.google.com/")
        XCTAssertEqual(found["state"], attempt.state)
        XCTAssertEqual(found["code_challenge"], MailOAuth.challenge(for: attempt.verifier))
        XCTAssertEqual(found["code_challenge_method"], "S256")
        XCTAssertEqual(found["access_type"], "offline")
        XCTAssertEqual(found["prompt"], "consent")
        XCTAssertNil(found["login_hint"])
        XCTAssertNil(found["client_secret"], "the secret never goes in the page address")
        XCTAssertFalse(attempt.url.absoluteString.contains("shh"))
        XCTAssertFalse(attempt.url.absoluteString.contains(attempt.verifier))
        // Everything is escaped, so nothing in a value can add a field of its own.
        XCTAssertTrue(attempt.url.absoluteString.contains("scope=https%3A%2F%2Fmail.google.com%2F"))
        XCTAssertNotEqual(oauth.begin().state, attempt.state)
    }

    func testHintGoesInOnlyWhenAsked() {
        let oauth = MailOAuth(.google(clientID: "id"))
        XCTAssertEqual(query(oauth.begin(hint: "me+tag@test.example").url)["login_hint"], "me+tag@test.example")
        XCTAssertTrue(oauth.begin(hint: "me+tag@test.example").url.absoluteString.contains("login_hint=me%2Btag%40test.example"))
    }

    func testMicrosoftAddress() {
        let settings = MailOAuth.Settings.microsoft(clientID: "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(settings.authorizeURL.absoluteString, "https://login.microsoftonline.com/common/oauth2/v2.0/authorize")
        XCTAssertEqual(settings.tokenURL.absoluteString, "https://login.microsoftonline.com/common/oauth2/v2.0/token")
        XCTAssertNil(settings.clientSecret)
        let found = query(MailOAuth(settings).begin().url)
        XCTAssertEqual(found["scope"], "https://outlook.office.com/IMAP.AccessAsUser.All https://outlook.office.com/SMTP.Send offline_access")
        XCTAssertEqual(found["redirect_uri"], "http://localhost")
        XCTAssertEqual(found["code_challenge_method"], "S256")
        XCTAssertEqual(MailOAuth.Settings.microsoft(clientID: "x", tenant: "consumers").tokenURL.absoluteString,
                       "https://login.microsoftonline.com/consumers/oauth2/v2.0/token")
    }

    func testFastmailAddress() {
        let settings = MailOAuth.Settings.fastmail(clientID: "abc")
        XCTAssertEqual(settings.authorizeURL.absoluteString, "https://api.fastmail.com/oauth/authorize")
        XCTAssertEqual(settings.tokenURL.absoluteString, "https://api.fastmail.com/oauth/refresh")
        XCTAssertEqual(settings.registerURL?.absoluteString, "https://api.fastmail.com/oauth/register")
        XCTAssertEqual(settings.issuer, "https://api.fastmail.com")
        let found = query(MailOAuth(settings).begin().url)
        XCTAssertEqual(found["scope"], "urn:ietf:params:oauth:scope:mail offline_access")
        XCTAssertEqual(found["redirect_uri"], "http://127.0.0.1/")
        XCTAssertNil(found["resource"])
    }

    func testResourcesAreRepeated() {
        var settings = MailOAuth.Settings.fastmail(clientID: "abc")
        settings.resources = ["https://one.test.example", "https://two.test.example"]
        let text = MailOAuth(settings).begin().url.absoluteString
        XCTAssertTrue(text.contains("resource=https%3A%2F%2Fone.test.example&resource=https%3A%2F%2Ftwo.test.example"))
    }

    func testSettingsSurviveSaving() throws {
        let settings = MailOAuth.Settings.google(clientID: "id", clientSecret: "shh")
        let back = try JSONDecoder().decode(MailOAuth.Settings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(back, settings)
    }

    // MARK: - Reading the redirect

    func testAnswerGivesTheCode() throws {
        let url = URL(string: "http://127.0.0.1:53682/?state=abc&code=4%2F0AbC-d_e&scope=https://mail.google.com/")!
        XCTAssertEqual(try MailOAuth.answer(from: url, expecting: "abc"), "4/0AbC-d_e")
        let afterHash = URL(string: "http://localhost/#code=xyz&state=abc")!
        XCTAssertEqual(try MailOAuth.answer(from: afterHash, expecting: "abc"), "xyz")
    }

    func testAnswerWithWrongOrMissingStateIsDropped() {
        for text in ["http://127.0.0.1:53682/?state=other&code=123", "http://127.0.0.1:53682/?code=123", "http://127.0.0.1:53682/"] {
            XCTAssertThrowsError(try MailOAuth.answer(from: URL(string: text)!, expecting: "abc")) {
                XCTAssertEqual(($0 as? MailOAuthError)?.kind, .stateMismatch)
            }
        }
        // An empty state never matches, even an empty one in the answer.
        XCTAssertThrowsError(try MailOAuth.answer(from: URL(string: "http://127.0.0.1/?state=&code=1")!, expecting: "")) {
            XCTAssertEqual(($0 as? MailOAuthError)?.kind, .stateMismatch)
        }
    }

    func testAnswerWithAnError() {
        let denied = URL(string: "http://localhost/?error=access_denied&error_description=The+user+said+no&state=abc")!
        XCTAssertThrowsError(try MailOAuth.answer(from: denied, expecting: "abc")) {
            let error = $0 as? MailOAuthError
            XCTAssertEqual(error?.kind, .denied)
            XCTAssertEqual(error?.code, "access_denied")
            XCTAssertEqual(error?.detail, "The user said no")
            XCTAssertEqual(error?.message, "The sign-in was cancelled on the provider's page. (access_denied: The user said no)")
        }
        let other = URL(string: "http://localhost/?error=invalid_scope&state=abc")!
        XCTAssertThrowsError(try MailOAuth.answer(from: other, expecting: "abc")) {
            XCTAssertEqual(($0 as? MailOAuthError)?.kind, .server)
            XCTAssertEqual(($0 as? MailOAuthError)?.code, "invalid_scope")
        }
        XCTAssertThrowsError(try MailOAuth.answer(from: URL(string: "http://localhost/?state=abc")!, expecting: "abc")) {
            XCTAssertEqual(($0 as? MailOAuthError)?.kind, .noCode)
        }
    }

    func testAnswerFromAnotherSignInServerIsDropped() throws {
        let good = URL(string: "http://127.0.0.1/?code=1&state=abc&iss=https%3A%2F%2Fapi.fastmail.com")!
        XCTAssertEqual(try MailOAuth.answer(from: good, expecting: "abc", issuer: "https://api.fastmail.com"), "1")
        for text in ["http://127.0.0.1/?code=1&state=abc&iss=https%3A%2F%2Fevil.test.example", "http://127.0.0.1/?code=1&state=abc"] {
            XCTAssertThrowsError(try MailOAuth.answer(from: URL(string: text)!, expecting: "abc", issuer: "https://api.fastmail.com")) {
                XCTAssertEqual(($0 as? MailOAuthError)?.kind, .wrongIssuer)
            }
        }
    }

    func testIsAnswerOnlyForTheRedirectAddress() {
        let google = MailOAuth(.google(clientID: "id"))
        XCTAssertTrue(google.isAnswer(URL(string: "http://127.0.0.1:53682/?code=1&state=2")!))
        XCTAssertTrue(google.isAnswer(URL(string: "http://127.0.0.1:53682?code=1")!))
        XCTAssertFalse(google.isAnswer(URL(string: "http://127.0.0.1:9999/?code=1")!))
        XCTAssertFalse(google.isAnswer(URL(string: "https://127.0.0.1:53682/?code=1")!))
        XCTAssertFalse(google.isAnswer(URL(string: "http://127.0.0.1:53682/other?code=1")!))
        XCTAssertFalse(google.isAnswer(URL(string: "https://accounts.google.com/o/oauth2/v2/auth?redirect_uri=http://127.0.0.1:53682")!))
        let microsoft = MailOAuth(.microsoft(clientID: "id"))
        XCTAssertTrue(microsoft.isAnswer(URL(string: "http://LOCALHOST/?code=1")!))
        XCTAssertFalse(microsoft.isAnswer(URL(string: "http://localhost.test.example/?code=1")!))
    }

    // MARK: - Swapping the code for a token

    func testCodeIsSwappedForAToken() async throws {
        let web = MailOAuthStubHTTP([(#"{"access_token":"ya29.access","expires_in":3599,"refresh_token":"1//refresh","scope":"https://mail.google.com/","token_type":"Bearer"}"#, 200)])
        let oauth = MailOAuth(.google(clientID: "id-123", clientSecret: "shh"), http: web.call)
        let attempt = oauth.begin()
        let redirect = URL(string: "http://127.0.0.1:53682/?state=\(attempt.state)&code=the-code")!
        XCTAssertTrue(oauth.isAnswer(redirect))
        let token = try await oauth.finish(attempt, redirect: redirect, now: start)

        XCTAssertEqual(token.access, "ya29.access")
        XCTAssertEqual(token.refresh, "1//refresh")
        XCTAssertEqual(token.expiry, start.addingTimeInterval(3599))
        XCTAssertEqual(token.scope, ["https://mail.google.com/"])
        XCTAssertTrue(token.isFresh(at: start))
        XCTAssertTrue(token.isFresh(at: start.addingTimeInterval(3500)))
        XCTAssertFalse(token.isFresh(at: start.addingTimeInterval(3560)), "less than a minute left counts as run out")
        XCTAssertFalse(token.isFresh(at: start.addingTimeInterval(4000)))

        let request = web.requests[0]
        XCTAssertEqual(request.url?.absoluteString, "https://oauth2.googleapis.com/token")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        XCTAssertEqual(web.fields(), [
            "grant_type": "authorization_code", "code": "the-code", "redirect_uri": "http://127.0.0.1:53682",
            "client_id": "id-123", "code_verifier": attempt.verifier, "client_secret": "shh",
        ])
    }

    func testPublicClientSendsNoSecretAndOddAnswersAreRead() async throws {
        // Microsoft: no secret. The time as text and no scope in the answer are both handled.
        let web = MailOAuthStubHTTP([(#"{"access_token":"EwB.access","expires_in":"3600","refresh_token":"M.C5.refresh","token_type":"bearer"}"#, 200)])
        let oauth = MailOAuth(.microsoft(clientID: "app-id"), http: web.call)
        let token = try await oauth.token(code: "c", verifier: "v", now: start)
        XCTAssertEqual(token.expiry, start.addingTimeInterval(3600))
        XCTAssertEqual(token.scope, oauth.settings.scopes, "no scope in the answer means what was asked for")
        XCTAssertNil(web.fields()["client_secret"])
        XCTAssertEqual(web.fields()["redirect_uri"], "http://localhost")
    }

    func testWrongStateNeverReachesTheWeb() async {
        let web = MailOAuthStubHTTP()
        let oauth = MailOAuth(.google(clientID: "id"), http: web.call)
        let attempt = oauth.begin()
        let error = await oauthError { _ = try await oauth.finish(attempt, redirect: URL(string: "http://127.0.0.1:53682/?state=forged&code=x")!) }
        XCTAssertEqual(error?.kind, .stateMismatch)
        XCTAssertEqual(web.requests.count, 0)
    }

    func testFastmailAnswerMustNameItsServer() async throws {
        let web = MailOAuthStubHTTP([(#"{"access_token":"fm.access","expires_in":3600,"refresh_token":"fm.refresh","scope":"urn:ietf:params:oauth:scope:mail offline_access","token_type":"Bearer"}"#, 200)])
        let oauth = MailOAuth(.fastmail(clientID: "abc"), http: web.call)
        let attempt = oauth.begin()
        let missing = await oauthError { _ = try await oauth.finish(attempt, redirect: URL(string: "http://127.0.0.1/?state=\(attempt.state)&code=x")!) }
        XCTAssertEqual(missing?.kind, .wrongIssuer)
        XCTAssertEqual(web.requests.count, 0)
        let token = try await oauth.finish(attempt, redirect: URL(string: "http://127.0.0.1/?state=\(attempt.state)&code=x&iss=https%3A%2F%2Fapi.fastmail.com")!)
        XCTAssertEqual(token.scope, ["urn:ietf:params:oauth:scope:mail", "offline_access"])
        XCTAssertNil(web.fields()["client_secret"])
    }

    // MARK: - Renewing

    func testRefreshKeepsTheOldRefreshTokenWhenNoneComesBack() async throws {
        let web = MailOAuthStubHTTP([(#"{"access_token":"new.access","expires_in":3599,"token_type":"Bearer"}"#, 200)])
        let oauth = MailOAuth(.google(clientID: "id-123", clientSecret: "shh"), http: web.call)
        let old = MailToken(access: "old.access", refresh: "1//refresh", expiry: start.addingTimeInterval(-10), scope: ["https://mail.google.com/"])
        XCTAssertFalse(old.isFresh(at: start))
        let token = try await oauth.refresh(old, now: start)
        XCTAssertEqual(token.access, "new.access")
        XCTAssertEqual(token.refresh, "1//refresh")
        XCTAssertEqual(token.scope, ["https://mail.google.com/"])
        XCTAssertTrue(token.isFresh(at: start))
        XCTAssertEqual(web.fields(), ["grant_type": "refresh_token", "refresh_token": "1//refresh", "client_id": "id-123", "client_secret": "shh"])
    }

    func testRefreshTakesTheNewRefreshTokenWhenOneComesBack() async throws {
        let web = MailOAuthStubHTTP([(#"{"access_token":"new.access","expires_in":3600,"refresh_token":"second","scope":"a b"}"#, 200)])
        let oauth = MailOAuth(.microsoft(clientID: "app-id"), http: web.call)
        let token = try await oauth.refresh(MailToken(access: "old", refresh: "first", scope: ["a"]), now: start)
        XCTAssertEqual(token.refresh, "second")
        XCTAssertEqual(token.scope, ["a", "b"])
    }

    func testRefreshWithoutARefreshTokenAsksForSignIn() async {
        let web = MailOAuthStubHTTP()
        let oauth = MailOAuth(.google(clientID: "id"), http: web.call)
        let error = await oauthError { _ = try await oauth.refresh(MailToken(access: "a")) }
        XCTAssertEqual(error?.kind, .signInAgain)
        XCTAssertEqual(web.requests.count, 0)
    }

    // MARK: - Errors

    func testRevokedSignIn() async {
        let web = MailOAuthStubHTTP([(#"{"error":"invalid_grant","error_description":"Token has been expired or revoked."}"#, 400)])
        let oauth = MailOAuth(.google(clientID: "id"), http: web.call)
        let error = await oauthError { _ = try await oauth.refresh(MailToken(access: "a", refresh: "r")) }
        XCTAssertEqual(error?.kind, .signInAgain)
        XCTAssertEqual(error?.code, "invalid_grant")
        XCTAssertEqual(error?.detail, "Token has been expired or revoked.")
        XCTAssertEqual(error?.status, 400)
        XCTAssertEqual(error?.message, "The saved sign-in is no longer good. Sign in again. (invalid_grant: Token has been expired or revoked.)")
    }

    func testPassingProblemIsNotASignOut() async {
        let web = MailOAuthStubHTTP([(#"{"error":"invalid_grant","temporary":true}"#, 400), (#"{"error":"temporarily_unavailable"}"#, 503)])
        let oauth = MailOAuth(.fastmail(clientID: "abc"), http: web.call)
        let first = await oauthError { _ = try await oauth.refresh(MailToken(access: "a", refresh: "r")) }
        XCTAssertEqual(first?.kind, .tryLater)
        let second = await oauthError { _ = try await oauth.refresh(MailToken(access: "a", refresh: "r")) }
        XCTAssertEqual(second?.kind, .tryLater)
    }

    func testOtherServerErrorsAndUnreadableAnswers() async {
        let web = MailOAuthStubHTTP([
            (#"{"error":"invalid_client","error_description":"AADSTS700016: Application was not found."}"#, 401),
            ("<html>Bad gateway</html>", 502),
            (#"{"token_type":"Bearer"}"#, 200),
            (#"{"access_token":"x","token_type":"DPoP"}"#, 200),
            (#"{"access_token":"x"}"#, 500),
        ])
        let oauth = MailOAuth(.microsoft(clientID: "app-id"), http: web.call)
        let wrongApp = await oauthError { _ = try await oauth.token(code: "c", verifier: "v") }
        XCTAssertEqual(wrongApp?.kind, .server)
        XCTAssertEqual(wrongApp?.code, "invalid_client")
        for _ in 0..<4 {
            let error = await oauthError { _ = try await oauth.token(code: "c", verifier: "v") }
            XCTAssertEqual(error?.kind, .badAnswer)
        }
    }

    func testWebFailureAndUnsafeAddress() async {
        let web = MailOAuthStubHTTP()
        web.failure = URLError(.notConnectedToInternet)
        let oauth = MailOAuth(.google(clientID: "id"), http: web.call)
        let offline = await oauthError { _ = try await oauth.token(code: "c", verifier: "v") }
        XCTAssertEqual(offline?.kind, .network)

        var settings = MailOAuth.Settings.google(clientID: "id")
        settings.tokenURL = URL(string: "http://oauth2.test.example/token")!
        let plain = MailOAuthStubHTTP()
        let error = await oauthError { _ = try await MailOAuth(settings, http: plain.call).token(code: "c", verifier: "v") }
        XCTAssertEqual(error?.kind, .badAnswer)
        XCTAssertEqual(plain.requests.count, 0, "a code is never sent to an address that is not https")
    }

    func testTokenIsNotPrinted() throws {
        let token = MailToken(access: "very-secret-access", refresh: "very-secret-refresh", expiry: start, scope: ["mail"])
        XCTAssertFalse("\(token)".contains("very-secret"))
        XCTAssertFalse(String(reflecting: token).contains("very-secret"))
        XCTAssertEqual(try JSONDecoder().decode(MailToken.self, from: JSONEncoder().encode(token)), token)
        XCTAssertTrue(MailToken(access: "a").isFresh, "no end time counts as good")
        XCTAssertFalse(MailToken(access: "").isFresh)
    }

    // MARK: - Signing the app up

    func testRegisterAsksTheWayTheDraftSays() async throws {
        let web = MailOAuthStubHTTP([(#"{"client_id":"made-up-id","client_name":"Test Mail"}"#, 201)])
        let id = try await MailOAuth.register(
            at: URL(string: "https://api.test.example/oauth/register")!, name: "Test Mail",
            redirectURIs: ["http://127.0.0.1/"], scopes: ["urn:ietf:params:oauth:scope:mail", "offline_access"],
            site: URL(string: "https://app.test.example"), softwareID: "test-mail", softwareVersion: "1.0", http: web.call)
        XCTAssertEqual(id, "made-up-id")
        let request = web.requests[0]
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let sent = try XCTUnwrap(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(sent["client_name"] as? String, "Test Mail")
        XCTAssertEqual(sent["redirect_uris"] as? [String], ["http://127.0.0.1/"])
        XCTAssertEqual(sent["token_endpoint_auth_method"] as? String, "none")
        XCTAssertEqual(sent["grant_types"] as? [String], ["authorization_code", "refresh_token"])
        XCTAssertEqual(sent["response_types"] as? [String], ["code"])
        XCTAssertEqual(sent["scope"] as? String, "urn:ietf:params:oauth:scope:mail offline_access")
        XCTAssertEqual(sent["client_uri"] as? String, "https://app.test.example")
        XCTAssertEqual(sent["software_id"] as? String, "test-mail")
        XCTAssertEqual(sent["software_version"] as? String, "1.0")
    }

    func testRegisterRefused() async {
        let web = MailOAuthStubHTTP([(#"{"error":"invalid_redirect_uri","error_description":"Not a loopback address"}"#, 400), ("{}", 201)])
        let endpoint = URL(string: "https://api.test.example/oauth/register")!
        let refused = await oauthError { _ = try await MailOAuth.register(at: endpoint, name: "T", redirectURIs: ["https://x.test.example"], scopes: [], http: web.call) }
        XCTAssertEqual(refused?.kind, .server)
        XCTAssertEqual(refused?.code, "invalid_redirect_uri")
        let empty = await oauthError { _ = try await MailOAuth.register(at: endpoint, name: "T", redirectURIs: [], scopes: [], http: web.call) }
        XCTAssertEqual(empty?.kind, .badAnswer)
    }
}
