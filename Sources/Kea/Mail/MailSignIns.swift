import AppKit
import Foundation
import KeaCore

/// How Kea proves to a mail server who you are: a password kept in the Mac's Keychain, or a sign-in on the
/// provider's own page that hands Kea a token.
@MainActor
enum MailSignIns {
    // MARK: Lines to servers

    /// Opens a line to a mail server. Without encryption only to this Mac itself, or to a server the person
    /// said has none (the account's "None", which Kea warned about when it was picked).
    nonisolated static let link: MailSession.LinkMaker = { host, port, wire, use in
        let patience: TimeInterval
        var connect: TimeInterval = 20
        switch use {
        case .watch: patience = MailSession.idleWait + 90
        case .work: patience = 90
        case .send: patience = 180
        case .probe: patience = 8; connect = 6
        }
        return try await NetMailLink.open(host: host, port: port, security: wire, connectTimeout: connect, readTimeout: patience)
    }

    /// Opens a line to a JMAP server. A web server waits to be asked, so nothing is waited for here.
    /// Without encryption only when the person typed an address that starts with http://, which Kea warned about.
    nonisolated static let webLink: JMAPClient.LinkMaker = { address, use in
        var read: TimeInterval = 90, write: TimeInterval = 120
        switch use {
        case .work: break
        // The server sends a sign of life every half minute. Two in a row missing means the line is dead.
        case .watch: read = 100; write = 30
        case .probe: read = 15; write = 15
        }
        return try await NetMailLink.open(host: address.host, port: address.port, security: address.wire, readTimeout: read, writeTimeout: write,
                                          speaksFirst: false)
    }

    // MARK: Secrets

    /// The secret a session signs in with, renewed first when it is a token about to run out.
    nonisolated static func fresh(for account: MailAccount) async throws -> MailSecret {
        try await renewIfNeeded(account)
    }

    /// Renewals in flight, by account. Two at once must never happen: some providers cancel the whole
    /// sign-in when an old renewal token is used a second time.
    private static var renewing: [String: Task<MailSecret, Error>] = [:]

    private static func renewIfNeeded(_ account: MailAccount) async throws -> MailSecret {
        let secret = MailModel.secret(of: account.id)
        guard account.signIn != .password else { return secret }
        // A token with no end time is used until the server refuses it.
        if !secret.accessToken.isEmpty, secret.expires == 0 || secret.expires - Date().timeIntervalSince1970 > 120 { return secret }
        if let running = renewing[account.id] { return try await running.value }
        guard !secret.refreshToken.isEmpty else { throw MailSignInError("\(account.address) must sign in again.") }
        guard let oauth = oauth(for: account.signIn) else {
            throw MailSignInError("The sign-in app for \(account.provider) is missing. Add it in Settings › Mail.")
        }
        let task = Task { @MainActor () throws -> MailSecret in
            do {
                let token = try await oauth.refresh(MailToken(access: secret.accessToken, refresh: secret.refreshToken,
                                                              expiry: secret.expires > 0 ? Date(timeIntervalSince1970: secret.expires) : nil))
                // Microsoft and Fastmail hand out a new renewal token every time: the old one is dead now.
                let renewed = MailSecret(accessToken: token.access, refreshToken: token.refresh ?? secret.refreshToken,
                                         expires: token.expiry?.timeIntervalSince1970 ?? 0)
                MailModel.keep(renewed, for: account.id)
                return renewed
            } catch let error as MailOAuthError {
                throw MailSignInError(error.message, signIn: error.kind != .network)
            }
        }
        renewing[account.id] = task
        defer { renewing[account.id] = nil }
        return try await task.value
    }

    // MARK: Sign-in apps

    /// The Google secret that goes with the user's own Google app ID. Google does not treat it as a secret
    /// for desktop apps, but it still stays out of plain files.
    static var googleSecret: String {
        get { Keychain.read("mail-google-app") }
        set { Keychain.write("mail-google-app", newValue) }
    }

    /// The provider's sign-in service for one way of signing in, or nil when its app ID is not set yet.
    static func oauth(for way: MailSignIn) -> MailOAuth? {
        #if DEBUG
        if let test = DebugState.mailOAuth { return test }
        #endif
        let prefs = MailModel.shared.prefs
        switch way {
        case .password:
            return nil
        case .google:
            guard !prefs.googleClientID.isEmpty else { return nil }
            let secret = googleSecret
            return MailOAuth(.google(clientID: prefs.googleClientID, clientSecret: secret.isEmpty ? nil : secret))
        case .microsoft:
            guard !prefs.microsoftClientID.isEmpty else { return nil }
            return MailOAuth(.microsoft(clientID: prefs.microsoftClientID))
        case .fastmail:
            guard !prefs.fastmailClientID.isEmpty else { return nil }
            return MailOAuth(.fastmail(clientID: prefs.fastmailClientID))
        }
    }

    static func ready(_ way: MailSignIn) -> Bool { way == .password || oauth(for: way) != nil }

    // MARK: Signing in on the provider's page

    private struct Waiting {
        let oauth: MailOAuth
        let attempt: MailOAuth.Attempt
        weak var tab: WebTab?
        let done: CheckedContinuation<MailToken, Error>
    }

    private static var waiting: Waiting?

    /// True while a provider's sign-in page is open and Kea waits for its answer.
    static var isWaiting: Bool { waiting != nil }

    /// Opens the provider's sign-in page in a tab of the given desk and waits until the person is done there.
    /// The page hands its answer to an address on this Mac; Kea reads it off the tab and never loads it.
    static func signIn(_ way: MailSignIn, address: String, desk: Desk?) async throws -> MailToken {
        guard let oauth = oauth(for: way) else { throw MailSignInError("The sign-in app is missing. Add it in Settings › Mail.") }
        cancel()
        let browser = AppModel.shared.browser
        let attempt = oauth.begin(hint: address.isEmpty ? nil : address)
        if let desk, desk.id != browser.desk.id { browser.switchDesk(desk) }
        let tab = browser.newTab(url: attempt.url, in: desk)
        return try await withCheckedThrowingContinuation { done in
            waiting = Waiting(oauth: oauth, attempt: attempt, tab: tab, done: done)
        }
    }

    /// Gives up on a sign-in that is waiting for the person.
    static func cancel() {
        guard let now = waiting else { return }
        waiting = nil
        now.done.resume(throwing: CancellationError())
    }

    /// Called for every page a tab is about to load. True when the address is the sign-in page's answer:
    /// the tab must not load it, and Kea takes it from here.
    static func catches(_ url: URL, in tab: WebTab) -> Bool {
        guard let now = waiting, now.oauth.isAnswer(url) else { return false }
        waiting = nil
        Task { @MainActor in
            do {
                let token = try await now.oauth.finish(now.attempt, redirect: url)
                now.done.resume(returning: token)
            } catch let error as MailOAuthError {
                now.done.resume(throwing: MailSignInError(error.message))
            } catch {
                now.done.resume(throwing: error)
            }
            // The sign-in tab has done its job.
            if let open = now.tab { AppModel.shared.browser.close(open) }
        }
        return true
    }

    /// The sign-in tab was closed before the provider answered.
    static func closed(_ tab: WebTab) {
        guard let now = waiting, now.tab === tab else { return }
        cancel()
    }
}
