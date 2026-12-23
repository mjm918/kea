import AppKit
import KeaCore
import Observation
import SwiftUI

/// One row of the "Add a mail account" list.
struct MailAddChoice: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let way: MailSignIn
    /// What the three steps box says.
    let steps: [String]
    let footnote: String

    static let all: [MailAddChoice] = [
        MailAddChoice(id: "gmail", title: "Gmail", subtitle: "With an app password from Google.", way: .password,
                      steps: ["Kea opens Google’s app password page in the desk you pick.", "You make a password named Kea and copy it.",
                              "You paste it here. Kea keeps it in the Mac’s Keychain."],
                      footnote: "It needs 2-Step Verification on the Google account. Some work Google accounts do not allow app passwords: Kea says so and shows the other way."),
        MailAddChoice(id: "outlook", title: "Outlook and Hotmail", subtitle: "Sign in with Microsoft.", way: .microsoft,
                      steps: ["Kea opens Microsoft’s sign-in page in the desk you pick.", "You sign in there and allow mail.",
                              "Kea gets a key for mail only and keeps it in the Mac’s Keychain."],
                      footnote: "Microsoft takes no passwords from mail apps any more, so this is the only way."),
        MailAddChoice(id: "icloud", title: "iCloud Mail", subtitle: "With an app password from Apple.", way: .password,
                      steps: ["Kea opens Apple’s account page in the desk you pick.", "Under Sign-In and Security you make an app-specific password and copy it.",
                              "You paste it here. Kea keeps it in the Mac’s Keychain."],
                      footnote: "Your Apple Account password itself is refused by Apple’s mail servers."),
        MailAddChoice(id: "fastmail", title: "Fastmail", subtitle: "With an app password from Fastmail.", way: .password,
                      steps: ["Kea opens Fastmail’s app password page in the desk you pick.", "You make a password for Mail (IMAP and SMTP) and copy it.",
                              "You paste it here. Kea keeps it in the Mac’s Keychain."],
                      footnote: ""),
        MailAddChoice(id: "yahoo", title: "Yahoo Mail", subtitle: "With an app password from Yahoo.", way: .password,
                      steps: ["Kea opens Yahoo’s account security page in the desk you pick.", "You make an app password and copy it.",
                              "You paste it here. Kea keeps it in the Mac’s Keychain."],
                      footnote: ""),
        MailAddChoice(id: "other", title: "Other mail", subtitle: "Any IMAP, POP or JMAP server, with its address and password.", way: .password,
                      steps: ["You pick IMAP, POP or JMAP and type your address and password.", "Kea fills in the servers it knows. You can change every part of them.",
                              "Kea tries to get and send mail, says which step works, then keeps the password in the Mac’s Keychain."],
                      footnote: "Your mail host or your work IT person knows the server names. The settings your other mail app shows work here too."),
    ]

    /// Where the person makes the password, when Kea knows the page.
    var passwordPage: URL? {
        switch id {
        case "fastmail": URL(string: "https://app.fastmail.com/settings/security/apps")
        case "yahoo": URL(string: "https://login.yahoo.com/account/security")
        default: MailProvider.named(id)?.makePasswordURL
        }
    }
}

/// What the person has picked and typed while adding an account. It lives in the model, so leaving Mail for a
/// tab (to make a password, to sign in) and coming back loses nothing.
@MainActor @Observable
final class MailAddModel {
    enum Step { case pick, fields, waiting }

    var step = Step.pick
    var choice = MailAddChoice.all[0]
    var deskID: String
    var displayName = NSFullUserName()
    var address = ""
    var password = ""
    /// Gmail with the person's own Google app, or Fastmail with its sign-in page, instead of an app password.
    var usePage = false
    var user = ""
    var imapHost = ""
    var imapPort = "993"
    var imapWire = MailWire.tls
    var smtpHost = ""
    var smtpPort = "465"
    var smtpWire = MailWire.tls
    /// IMAP, POP or JMAP, for "Other mail".
    var server = MailServerType.imap
    /// JMAP: the server's web address, as typed. "http://" is allowed, after a warning.
    var jmapURL = ""
    /// JMAP: what is typed as the password is a token.
    var jmapToken = false
    /// The sending server's own name and password. Empty means the same as for getting mail.
    var smtpUser = ""
    var smtpPassword = ""
    var smtpSignsIn = true
    var popLeaves = true
    var popRemoveAfterDays = 0
    var popRemoveDeleted = false
    var popEveryMinutes = 5
    /// Certificates the Mac does not know that the person chose to trust: "host:port" to the fingerprint.
    var pinned: [String: String] = [:]
    /// Find Settings is knocking on the usual server names.
    var finding = false
    /// What Find Settings found, in a sentence.
    var foundWords: String?
    /// The settings few accounts need show: a sending name and password of its own, and what POP leaves on the server.
    var advanced = false
    var showPassword = false
    /// What the last try of the servers found, step by step.
    var report: MailCheckReport?
    /// The person was told what "None" means, and said yes.
    var agreedToOpen = false
    var problem: String?
    var busy = false
    /// The account being fixed, when this is "sign in again" and not a new account.
    var fixing: MailAccount?

    init(fixing: MailAccount? = nil) {
        deskID = fixing?.deskID ?? AppModel.shared.browser.desk.id
        guard let fixing else { return }
        self.fixing = fixing
        choice = MailAddChoice.all.first { $0.id == fixing.provider } ?? MailAddChoice.all.last!
        usePage = fixing.signIn != .password && choice.way == .password
        displayName = fixing.displayName
        address = fixing.address
        user = fixing.user == fixing.address ? "" : fixing.user
        imapHost = fixing.imapHost; imapPort = String(fixing.imapPort); imapWire = fixing.imapWire
        smtpHost = fixing.smtpHost; smtpPort = String(fixing.smtpPort); smtpWire = fixing.smtpWire
        server = fixing.server
        if fixing.isJMAP { jmapURL = fixing.jmapAddress.text; jmapToken = fixing.jmapToken }
        smtpUser = fixing.smtpUser; smtpSignsIn = fixing.smtpSignsIn
        popLeaves = fixing.popLeaves; popRemoveAfterDays = fixing.popRemoveAfterDays; popRemoveDeleted = fixing.popRemoveDeleted
        popEveryMinutes = fixing.popEveryMinutes
        pinned = fixing.pinned
        // Whoever set "None" before was told what it means then.
        agreedToOpen = fixing.notPrivate
        advanced = !smtpUser.isEmpty || !smtpSignsIn || !popLeaves || popRemoveAfterDays != 0 || popRemoveDeleted || popEveryMinutes != 5 || jmapToken
        step = .fields
    }

    var isOther: Bool { choice.id == "other" }
    /// "IMAP", "POP" or "JMAP", for labels.
    var serverName: String { server == .pop ? "POP" : (server == .jmap ? "JMAP" : "IMAP") }
    var isJMAP: Bool { isOther && server == .jmap }
    /// JMAP: the typed web address, read. Nil while it is not one.
    var jmapPlace: JMAPAddress? { JMAPAddress.parse(jmapURL) }
    /// True when the password or the mail would travel in the open with what is picked now.
    var notPrivate: Bool {
        guard isOther else { return false }
        return server == .jmap ? jmapPlace?.wire == .open : (imapWire == .open || smtpWire == .open)
    }

    /// The port a server usually listens on.
    static func usualPort(incoming: Bool, server: MailServerType, wire: MailWire) -> Int {
        guard incoming else { return wire == .tls ? 465 : (wire == .startTLS ? 587 : 25) }
        switch server {
        case .imap: return wire == .tls ? 993 : 143
        case .pop: return wire == .tls ? 995 : 110
        case .jmap: return wire == .tls ? 443 : 80
        }
    }

    /// The port follows the security pick, unless the person typed a port of their own.
    func securityChanged(incoming: Bool, from old: MailWire, to new: MailWire) {
        let was = String(Self.usualPort(incoming: incoming, server: server, wire: old))
        let now = String(Self.usualPort(incoming: incoming, server: server, wire: new))
        if incoming { if imapPort == was || imapPort.isEmpty { imapPort = now } } else if smtpPort == was || smtpPort.isEmpty { smtpPort = now }
        report = nil
    }

    /// IMAP and POP listen on other ports, and their servers often have other names.
    func serverChanged(from old: MailServerType, to new: MailServerType) {
        // A JMAP server is one web address: there are no ports or server names to carry over.
        guard old != .jmap, new != .jmap else {
            if !notPrivate { agreedToOpen = false }
            report = nil
            return
        }
        if imapPort == String(Self.usualPort(incoming: true, server: old, wire: imapWire)) || imapPort.isEmpty {
            imapPort = String(Self.usualPort(incoming: true, server: new, wire: imapWire))
        }
        if let domain = MailProvider.domain(of: address) {
            if new == .pop, imapHost == "imap.\(domain)" { imapHost = "pop.\(domain)" }
            if new == .imap, imapHost == "pop.\(domain)" { imapHost = "imap.\(domain)" }
        }
        report = nil
    }

    /// How this account signs in, with what is picked now.
    var way: MailSignIn {
        if choice.way != .password { return choice.way }
        guard usePage else { return .password }
        return choice.id == "gmail" ? .google : (choice.id == "fastmail" ? .fastmail : .password)
    }

    /// The other way this provider offers, when its sign-in app is set up.
    var pageWay: MailSignIn? {
        switch choice.id {
        case "gmail": MailSignIns.ready(.google) ? .google : nil
        case "fastmail": MailSignIns.ready(.fastmail) ? .fastmail : nil
        default: nil
        }
    }

    var desk: Desk? { AppModel.shared.desks.first { $0.id == deskID } }

    var canGo: Bool {
        guard !busy, address.contains("@"), address.contains(".") else { return false }
        if way != .password { return MailSignIns.ready(way) }
        // An account that is being changed keeps its saved password when the field is left empty.
        guard !password.isEmpty || (fixing != nil && fixing?.signIn == .password) else { return false }
        if isJMAP { return jmapPlace != nil }
        return choice.id != "other" || (!imapHost.isEmpty && !smtpHost.isEmpty && Int(imapPort) != nil && Int(smtpPort) != nil)
    }

    /// Fills the servers for "Other mail" from the address, when the provider is one Kea knows.
    func guessServers() {
        guard choice.id == "other", imapHost.isEmpty || smtpHost.isEmpty, let found = MailProvider.guess(for: address) else { return }
        if imapHost.isEmpty {
            if server == .pop, let domain = MailProvider.domain(of: address) {
                imapHost = found.isGuess ? "pop.\(domain)" : found.imap.host.replacingOccurrences(of: "imap.", with: "pop.")
                imapWire = .tls; imapPort = "995"
            } else {
                imapHost = found.imap.host; imapPort = String(found.imap.port); imapWire = found.imap.security
            }
        }
        if smtpHost.isEmpty { smtpHost = found.smtp.host; smtpPort = String(found.smtp.port); smtpWire = found.smtp.security }
    }

    private func account() -> MailAccount {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = MailProvider.named(choice.id)
        // A JMAP server gets and sends mail at one web address: there is no second server.
        let web = isJMAP ? jmapPlace : nil
        let imap = preset?.imap ?? web.map { MailProvider.Server($0.host, $0.port, $0.wire) }
            ?? MailProvider.Server(imapHost.trimmingCharacters(in: .whitespaces), Int(imapPort) ?? 993, imapWire)
        let smtp = preset?.smtp ?? (web != nil ? MailProvider.Server("", 0, .tls)
            : MailProvider.Server(smtpHost.trimmingCharacters(in: .whitespaces), Int(smtpPort) ?? 465, smtpWire))
        var made = MailAccount(name: desk?.name ?? choice.title, address: address, displayName: displayName.trimmingCharacters(in: .whitespaces),
                               provider: choice.id, user: user.trimmingCharacters(in: .whitespaces), signIn: way,
                               imapHost: imap.host, imapPort: imap.port, imapWire: imap.security,
                               smtpHost: smtp.host, smtpPort: smtp.port, smtpWire: smtp.security, deskID: deskID,
                               trustedServers: MailAddModel.trusted(choice.id, imapHost: imap.host),
                               serverKeepsSent: ["gmail", "outlook"].contains(choice.id))
        if isOther {
            made.server = server
            made.smtpUser = smtpUser.trimmingCharacters(in: .whitespaces)
            made.smtpSignsIn = smtpSignsIn
            made.popLeaves = popLeaves; made.popRemoveAfterDays = popRemoveAfterDays; made.popRemoveDeleted = popRemoveDeleted
            made.popEveryMinutes = popEveryMinutes
            if let web {
                made.jmapPath = web.path
                made.jmapToken = jmapToken
                made.smtpUser = ""
                made.smtpSignsIn = true
            }
            // Only the certificates of the servers this account really uses are kept.
            let used = [MailTrust.key(host: imap.host, port: imap.port), MailTrust.key(host: smtp.host, port: smtp.port)]
            made.pinned = pinned.filter { used.contains($0.key) }
        }
        if let fixing {
            made.id = fixing.id; made.name = fixing.name; made.signature = fixing.signature; made.claude = fixing.claude
            made.quiet = fixing.quiet
        } else if MailModel.shared.accounts.contains(where: { $0.name == made.name }) {
            // Two accounts in one desk: tell them apart by the provider.
            made.name = choice.id == "other" ? (MailProvider.domain(of: address) ?? made.name) : choice.title
        }
        return made
    }

    /// The names a provider's own servers put on their sender checks. Only those lines are believed.
    static func trusted(_ provider: String, imapHost: String) -> [String] {
        switch provider {
        case "gmail": ["mx.google.com"]
        case "outlook": ["outlook.com", "protection.outlook.com"]
        case "icloud": ["icloud.com", "apple.com", "me.com"]
        case "fastmail": ["messagingengine.com", "fastmail.com"]
        case "yahoo": ["yahoo.com", "yahoodns.net"]
        default: [PublicSuffix.registrableDomain(of: imapHost)].filter { !$0.isEmpty }
        }
    }

    /// Opens the page where the app password is made, in the picked desk.
    func openPasswordPage() {
        guard let page = choice.passwordPage else { return }
        let browser = AppModel.shared.browser
        if let desk, desk.id != browser.desk.id { browser.switchDesk(desk) }
        browser.newTab(url: page, in: desk)
        AppModel.shared.toast("Copy the new password, then come back to Mail (⌃⌘M) and paste it.")
    }

    /// Signs in, tries both servers, and adds the account when they answer.
    func go() {
        guard canGo else { return }
        guard !notPrivate || agreedToOpen || askAboutOpen() else { return }
        problem = nil
        report = nil
        busy = true
        let way = way
        Task { @MainActor in
            defer { busy = false }
            do {
                var secret = MailSecret(password: password, smtpPassword: isOther ? smtpPassword : "")
                if let fixing, way == .password {
                    // Fields left empty keep what is saved.
                    let saved = MailModel.secret(of: fixing.id)
                    if secret.password.isEmpty { secret.password = saved.password }
                    if secret.smtpPassword.isEmpty, smtpUser == fixing.smtpUser { secret.smtpPassword = saved.smtpPassword }
                }
                if way != .password {
                    step = .waiting
                    let token = try await MailSignIns.signIn(way, address: address, desk: desk)
                    secret = MailSecret(accessToken: token.access, refreshToken: token.refresh ?? "", expires: token.expiry?.timeIntervalSince1970 ?? 0)
                    // Back to Mail: the sign-in tab took the person away.
                    AppModel.shared.browser.showMail()
                }
                step = .fields
                let account = account()
                let show: @Sendable (MailCheckReport) -> Void = { [weak self] soFar in
                    Task { @MainActor in if self?.busy == true { self?.report = soFar } }
                }
                let found = account.isJMAP ? await JMAPSession.check(account, secret: secret, link: MailSignIns.webLink, step: show)
                    : await MailCheck.run(account, secret: secret, link: MailSignIns.link, step: show)
                report = found
                guard found.ok else {
                    // The steps say what broke. A provider that only takes an app password gets a word on that too.
                    problem = found.signInRefused ? MailAddModel.advice(choice) : nil
                    return
                }
                let mail = MailModel.shared
                if fixing != nil {
                    mail.update(account, secret: secret)
                    AppModel.shared.toast("\(account.name) is signed in again.")
                } else {
                    mail.add(account, secret: secret)
                    AppModel.shared.toast("\(account.name) is added. Kea is getting your mail.")
                }
                password = ""
                smtpPassword = ""
                mail.adding = nil
            } catch is CancellationError {
                step = .fields
            } catch {
                step = .fields
                problem = MailAddModel.plain(error, choice: choice)
            }
        }
    }

    /// The server's refusal, with what to do about it.
    static func plain(_ error: Error, choice: MailAddChoice) -> String {
        let words = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        guard let sign = error as? MailSignInError, sign.signIn, let more = advice(choice) else { return words }
        return words + " " + more
    }

    /// What a provider that refuses a normal password wants in its place.
    static func advice(_ choice: MailAddChoice) -> String? {
        switch choice.id {
        case "gmail": "Google takes only an app password here, not your normal one. If your account cannot make one, your work admin has turned them off."
        case "icloud": "Apple takes only an app-specific password here, not your Apple Account password."
        case "yahoo", "fastmail": "Use an app password, not your normal one."
        default: nil
        }
    }

    /// Says once, in plain words, what "None" means. True when the person still wants it.
    private func askAboutOpen() -> Bool {
        let which = imapWire == .open && smtpWire == .open ? "both servers" : (imapWire == .open ? "the incoming server" : "the outgoing server")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Use this account without encryption?"
        alert.informativeText = isJMAP ? """
        The server address starts with http://. Your \(jmapToken ? "token" : "password") and every mail then travel in the open. Anyone on the same Wi-Fi, or on the way to the server, can read them.

        Only do this when your server has no https, or it sits on a network you trust. Kea marks this account as Not private.
        """ : """
        You picked None for \(which). Your password and every mail then travel in the open. Anyone on the same Wi-Fi, or on the way to the server, can read them.

        Only do this when your mail host has no encryption at all. Kea still switches encryption on whenever the server offers it, and marks this account as Not private.
        """
        alert.addButton(withTitle: "Use Without Encryption")
        alert.addButton(withTitle: "Cancel")
        agreedToOpen = alert.runModal() == .alertFirstButtonReturn
        return agreedToOpen
    }

    /// Takes the setting the test found working, and tries again.
    /// The person looked at a certificate the Mac does not know and chose to trust exactly that one.
    func trust(_ certificate: MailCertificate) {
        pinned[certificate.key] = certificate.fingerprint
        MailTrust.shared.add(certificate.fingerprint, for: certificate.key)
        report = nil
        go()
    }

    /// Knocks on the usual server names of the address's own domain and fills in what answers.
    func findSettings() {
        guard isOther, server != .jmap, !busy, !finding, let domain = MailProvider.domain(of: address.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            foundWords = "Type your email address first."
            return
        }
        finding = true
        foundWords = nil
        report = nil
        problem = nil
        let pop = server == .pop
        Task { @MainActor in
            let found = await MailCheck.find(domain: domain, pop: pop, link: MailSignIns.link)
            finding = false
            if let incoming = found.incoming { imapHost = incoming.host; imapPort = String(incoming.port); imapWire = incoming.wire }
            if let outgoing = found.outgoing { smtpHost = outgoing.host; smtpPort = String(outgoing.port); smtpWire = outgoing.wire }
            // A server with no encryption is only used after the warning was read and agreed to.
            if notPrivate { agreedToOpen = false }
            foundWords = found.words(pop: pop)
        }
    }

    func use(_ hint: MailCheckHint) {
        if hint.incoming { imapPort = String(hint.port); imapWire = hint.wire } else { smtpPort = String(hint.port); smtpWire = hint.wire }
        report = nil
        go()
    }
}

/// "Add a mail account": a card over the Mail area. It is not a sheet, so the tabs stay usable while you
/// make a password or sign in on the provider's page.
struct MailAddCard: View {
    @Bindable var model: MailAddModel
    /// Scrolls the card when it is taller than the window, so a test's result is never below the edge.
    var scroll: ScrollViewProxy?
    private let mail = MailModel.shared
    private let app = AppModel.shared
    @FocusState private var focus: Field?

    enum Field { case name, address, user, password, imap, smtp }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.fixing != nil ? (model.isOther ? "Account and servers" : "Sign in again") : "Add a mail account").font(.system(size: 14, weight: .semibold))
            Text(lead).font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 4).fixedSize(horizontal: false, vertical: true)
            Group {
                switch model.step {
                case .pick: pick
                case .fields: fields
                case .waiting: waiting
                }
            }
            .padding(.top, 14)
            if model.step == .fields, let words = model.foundWords, model.report == nil {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    Text(words).font(.system(size: 12)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.top, 12)
            }
            if model.step == .fields, let report = model.report { steps(report).padding(.top, 12) }
            if let problem = model.problem {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.secondary)
                    Text(problem).font(.system(size: 12)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.top, 12)
            }
            HStack(spacing: 8) {
                if model.busy || model.finding { ProgressView().controlSize(.small) }
                if model.busy, model.step == .fields { Text(model.isJMAP ? "Trying the server…" : "Trying the servers…").font(.system(size: 12)).foregroundStyle(.secondary) }
                if model.finding { Text("Looking for your servers…").font(.system(size: 12)).foregroundStyle(.secondary) }
                if model.isOther, !model.isJMAP, model.step == .fields, !model.busy, !model.finding {
                    Button("Find Settings") { model.findSettings() }
                        .help("Tries the usual server names and ports of your address. It only knocks: no name or password is sent.")
                }
                Spacer()
                switch model.step {
                case .pick:
                    Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                    Button("Continue") { model.step = .fields; model.problem = nil }.buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction)
                case .fields:
                    if model.fixing == nil { Button("Back") { model.step = .pick; model.problem = nil }.disabled(model.busy) }
                    Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                    Button(goLabel) { model.go() }.buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction).disabled(!model.canGo || model.finding)
                case .waiting:
                    Button("Cancel") { MailSignIns.cancel() }.keyboardShortcut(.cancelAction)
                }
            }
            .padding(.top, 16)
            .id("mail-add-foot")
        }
        .onChange(of: model.report) { _, new in
            guard new != nil else { return }
            withAnimation(.easeOut(duration: 0.2)) { scroll?.scrollTo("mail-add-foot", anchor: .bottom) }
        }
        .padding(22)
        .frame(maxWidth: model.isOther && model.step == .fields ? 580 : 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.22), radius: 30, y: 12)
        .onChange(of: model.step) { _, step in if step == .fields { focus = model.address.isEmpty ? .address : .password } }
    }

    private var lead: String {
        switch model.step {
        case .pick: "Kea opens the right page in your desk, where you are already signed in."
        case .fields: model.fixing != nil && model.isOther ? "Change what you need. A password field you leave empty keeps the saved password."
            : (model.way == .password ? "Mail stays on this Mac. The password goes in the Mac’s Keychain, not in a file." : "You sign in on \(providerName)’s own page. Kea never sees your password.")
        case .waiting: "Finish signing in in the tab Kea opened. This card waits for you."
        }
    }

    private var providerName: String {
        switch model.way {
        case .google: "Google"
        case .microsoft: "Microsoft"
        case .fastmail: "Fastmail"
        case .password: model.choice.title
        }
    }

    private var goLabel: String {
        if model.way != .password { return "Sign In with \(providerName)" }
        return model.fixing != nil ? (model.isOther ? "Save" : "Sign In") : "Add Account"
    }

    private func close() {
        MailSignIns.cancel()
        mail.adding = nil
        // A certificate trusted for an account that was not saved after all is forgotten.
        mail.syncPins()
    }

    // MARK: Step 1

    private var pick: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 0) {
                ForEach(Array(MailAddChoice.all.enumerated()), id: \.element.id) { index, choice in
                    if index > 0 { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }
                    Button { model.choice = choice; model.usePage = false } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(choice.title).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary)
                                Text(choice.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 50)
                        .background(model.choice == choice ? Color.primary.opacity(0.07) : .clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .simultaneousGesture(TapGesture(count: 2).onEnded { model.choice = choice; model.step = .fields })
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))

            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Use it in the desk").font(.system(size: 13))
                    Text("Links and sign-ins from this account open there.").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: $model.deskID) {
                    ForEach(app.desks) { desk in Label(desk.name, systemImage: Symbol.filled(desk.symbol)).tag(desk.id) }
                }
                .labelsHidden().fixedSize()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("\(model.choice.title) in 3 steps").font(.system(size: 13, weight: .medium))
                ForEach(Array(model.choice.steps.enumerated()), id: \.offset) { index, step in
                    Text("\(index + 1). \(step)").font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).padding(.leading, 8)
                }
                if model.choice.way == .microsoft, !MailSignIns.ready(.microsoft) {
                    Text("Kea needs a Microsoft app ID first. It is free. Add it in Settings › Mail › Sign-in apps.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if !model.choice.footnote.isEmpty {
                    Text(model.choice.footnote).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    // MARK: Step 2

    private var fields: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.isOther {
                otherFields
            } else {
                box {
                    row("Your name") {
                        TextField("", text: $model.displayName, prompt: Text("Shown on mail you send")).textFieldStyle(.plain).focused($focus, equals: .name)
                    }
                    line
                    row("Mail address") {
                        TextField("", text: $model.address, prompt: Text(model.choice.id == "gmail" ? "you@gmail.com" : "you@example.com")).textFieldStyle(.plain)
                            .focused($focus, equals: .address).textContentType(.username).disabled(model.fixing != nil)
                            .onSubmit { focus = .password }
                    }
                    if model.way == .password {
                        line
                        row("App password") {
                            SecureField("", text: $model.password, prompt: Text("Paste it here")).textFieldStyle(.plain)
                                .focused($focus, equals: .password).onSubmit { model.go() }
                        }
                    }
                }
            }

            if model.way == .password, model.choice.passwordPage != nil {
                HStack(spacing: 6) {
                    Text("No app password yet?").font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("Open \(pageOwner)’s Page in \(model.desk?.name ?? "the Desk")") { model.openPasswordPage() }.buttonStyle(LinkButtonStyle(size: 12))
                }
            }
            if let other = model.pageWay {
                HStack(spacing: 6) {
                    Text(model.usePage ? "Rather paste an app password?" : "App passwords turned off for you?").font(.system(size: 12)).foregroundStyle(.secondary)
                    Button(model.usePage ? "Use an App Password" : "Sign In on \(other == .google ? "Google" : "Fastmail")’s Page Instead") { model.usePage.toggle(); model.problem = nil }
                        .buttonStyle(BarButtonStyle(small: true)).fixedSize()
                }
            } else if model.choice.id == "gmail" {
                Text("App passwords turned off for you? Add your own Google app ID in Settings › Mail › Sign-in apps, then sign in on Google’s page.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if model.way != .password, !MailSignIns.ready(model.way) {
                HStack(spacing: 6) {
                    Text("Kea needs a \(providerName) app ID first. It is free.").font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("Open Settings › Mail") { (NSApp.delegate as? AppDelegate)?.showSettings(pane: "mail") }.buttonStyle(BarButtonStyle(small: true)).fixedSize()
                }
            }
        }
    }

    private var pageOwner: String {
        switch model.choice.id {
        case "gmail": "Google"
        case "icloud": "Apple"
        case "yahoo": "Yahoo"
        case "fastmail": "Fastmail"
        default: "the Provider"
        }
    }

    private var line: some View { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }

    /// One white box of rows.
    private func box<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
    }

    // MARK: Other mail: IMAP or POP, the way Outlook asks

    @ViewBuilder
    private var otherFields: some View {
        HStack(spacing: 10) {
            Picker("", selection: $model.server) {
                Text("IMAP").tag(MailServerType.imap)
                Text("POP").tag(MailServerType.pop)
                Text("JMAP").tag(MailServerType.jmap)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .disabled(model.fixing != nil)
            .onChange(of: model.server) { old, new in model.serverChanged(from: old, to: new) }
            Text(model.server == .pop ? "The server only has an inbox. Kea copies your mail to this Mac."
                 : (model.server == .jmap ? "Mail over the web. It stays on the server, in folders, and the same server sends it."
                                          : "Mail stays on the server, in folders, the same on every device."))
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        box {
            row("Your name") {
                TextField("", text: $model.displayName, prompt: Text("Shown on mail you send")).textFieldStyle(.plain).focused($focus, equals: .name)
            }
            line
            row("Email Address") {
                TextField("", text: $model.address, prompt: Text("you@example.com")).textFieldStyle(.plain)
                    .focused($focus, equals: .address).textContentType(.username).disabled(model.fixing != nil)
                    .onSubmit { model.guessServers(); focus = .password }
            }
        }
        .onChange(of: focus) { old, _ in if old == .address { model.guessServers() } }
        if model.server == .jmap { jmapFields } else { serverFields }
        if model.notPrivate {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "lock.open.fill").font(.system(size: 11)).foregroundStyle(.secondary)
                Text(model.server == .jmap
                     ? "Not private. With http://, your \(model.jmapToken ? "token" : "password") and your mail travel in the open. Use https:// when your server has it."
                     : "Not private. With None, your password and your mail travel in the open. Kea still switches encryption on when the server offers it.")
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        Toggle("Show Advanced Settings", isOn: $model.advanced.animation(.easeOut(duration: 0.18)))
            .toggleStyle(.switch).controlSize(.small).font(.system(size: 13))
    }

    /// A JMAP server: one web address gets the mail and sends it.
    @ViewBuilder
    private var jmapFields: some View {
        box {
            if !model.jmapToken {
                row("JMAP User Name") {
                    TextField("", text: $model.user, prompt: Text(model.address.isEmpty ? "Often your whole address" : model.address)).textFieldStyle(.plain)
                        .focused($focus, equals: .user)
                }
                line
            }
            row(model.jmapToken ? "JMAP Token" : "JMAP Password") {
                secret($model.password, prompt: model.fixing != nil ? "Leave empty to keep the saved one" : "").focused($focus, equals: .password).onSubmit { model.go() }
                Button(model.showPassword ? "Hide" : "Show") { model.showPassword.toggle() }.buttonStyle(BarButtonStyle(small: true)).fixedSize()
            }
            line
            row("Server Address") {
                TextField("", text: $model.jmapURL, prompt: Text("https://mail.example.com")).textFieldStyle(.plain)
                    .focused($focus, equals: .imap).autocorrectionDisabled().onSubmit { model.go() }
                    .onChange(of: model.jmapURL) { _, _ in
                        model.report = nil
                        if !model.notPrivate { model.agreedToOpen = false }
                    }
            }
        }
        if model.advanced {
            box {
                toggleRow("Sign in with a token, not a password", isOn: $model.jmapToken)
            }
            // Said as plain text: an example address must not turn into a link that opens a page.
            Text(verbatim: "Type the whole address when your server keeps JMAP at a path of its own, like https://mail.example.com/jmap/session. Kea sends your sign-in only to the server you type here, never to one it is sent on to.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// An IMAP or POP server, and the server that sends.
    @ViewBuilder
    private var serverFields: some View {
        box {
            row("\(model.serverName) User Name") {
                TextField("", text: $model.user, prompt: Text(model.address.isEmpty ? "Often your whole address" : model.address)).textFieldStyle(.plain)
                    .focused($focus, equals: .user)
            }
            line
            row("\(model.serverName) Password") {
                secret($model.password, prompt: model.fixing != nil ? "Leave empty to keep the saved one" : "").focused($focus, equals: .password).onSubmit { model.go() }
                Button(model.showPassword ? "Hide" : "Show") { model.showPassword.toggle() }.buttonStyle(BarButtonStyle(small: true)).fixedSize()
            }
            line
            server("Incoming Server", host: $model.imapHost, port: $model.imapPort, wire: $model.imapWire, incoming: true,
                   prompt: model.server == .pop ? "pop.example.com" : "imap.example.com")
        }
        box {
            if model.advanced {
                row("SMTP User Name") {
                    TextField("", text: $model.smtpUser, prompt: Text("The same as above")).textFieldStyle(.plain).disabled(!model.smtpSignsIn)
                }
                line
                row("SMTP Password") {
                    secret($model.smtpPassword, prompt: "The same as above").disabled(!model.smtpSignsIn).onSubmit { model.go() }
                }
                line
            }
            server("Outgoing Server", host: $model.smtpHost, port: $model.smtpPort, wire: $model.smtpWire, incoming: false, prompt: "smtp.example.com")
            if model.advanced {
                line
                toggleRow("The outgoing server needs no sign-in", isOn: Binding(get: { !model.smtpSignsIn }, set: { model.smtpSignsIn = !$0 }))
            }
        }
        if model.advanced {
            if model.server == .pop {
                box {
                    row("Check for mail") {
                        Picker("", selection: $model.popEveryMinutes) {
                            Text("Every minute").tag(1)
                            Text("Every 5 minutes").tag(5)
                            Text("Every 15 minutes").tag(15)
                            Text("Every 30 minutes").tag(30)
                        }
                        .labelsHidden().fixedSize()
                        Spacer(minLength: 0)
                    }
                    line
                    toggleRow("Leave a copy of mail on the server", isOn: $model.popLeaves)
                    line
                    row("Remove copies") {
                        Picker("", selection: $model.popRemoveAfterDays) {
                            Text("Never").tag(0)
                            Text("After 7 days").tag(7)
                            Text("After 14 days").tag(14)
                            Text("After 30 days").tag(30)
                            Text("After 90 days").tag(90)
                        }
                        .labelsHidden().fixedSize()
                        Spacer(minLength: 0)
                    }
                    .disabled(!model.popLeaves)
                    line
                    toggleRow("Remove a mail from the server when I delete it for good", isOn: $model.popRemoveDeleted).disabled(!model.popLeaves)
                }
                Text(model.popLeaves ? "Sent, Drafts, Archive and Trash of a POP account live on this Mac only. Other mail apps you use keep getting the same mail."
                                     : "Each mail is removed from the server as soon as it is on this Mac. No other app or device will get it.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// A password field that can show what was typed.
    @ViewBuilder
    private func secret(_ text: Binding<String>, prompt: String) -> some View {
        if model.showPassword {
            TextField("", text: text, prompt: Text(prompt)).textFieldStyle(.plain)
        } else {
            SecureField("", text: text, prompt: Text(prompt)).textFieldStyle(.plain)
        }
    }

    private func toggleRow(_ label: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(label).font(.system(size: 13))
            Spacer()
            Toggle("", isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
    }

    /// What the last try found, step by step, and the setting that would work when the test found one.
    private func steps(_ report: MailCheckReport) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(report.steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: step.state == .ok ? "checkmark.circle.fill" : (step.state == .failed ? "xmark.circle.fill" : "circle.dotted"))
                        .font(.system(size: 12))
                        .foregroundStyle(step.state == .failed ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .frame(width: 14)
                    Text(step.words).font(.system(size: 12, weight: step.state == .failed ? .medium : .regular))
                        .foregroundStyle(step.state == .notTried ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            if let certificate = report.certificate, !model.busy {
                certificateCard(certificate).padding(.top, 4)
            } else if let hint = report.hint, !model.busy {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(hint.words).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(hint.action) { model.use(hint) }.buttonStyle(BarButtonStyle()).fixedSize()
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// A certificate the Mac does not know: what it says, and the choice to trust exactly this one.
    private func certificateCard(_ certificate: MailCertificate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(certificate.changed ? "The certificate of \(certificate.host) changed" : "A certificate the Mac does not know")
                .font(.system(size: 13, weight: .semibold))
            Text(certificate.why).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Text("Server").foregroundStyle(.secondary)
                    Text(certificate.host + ", port " + String(certificate.port))
                }
                GridRow {
                    Text("Made for").foregroundStyle(.secondary)
                    Text(certificate.name).textSelection(.enabled)
                }
                GridRow {
                    Text("Good until").foregroundStyle(.secondary)
                    Text(certificate.until.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "Not said")
                }
                GridRow {
                    Text("Fingerprint").foregroundStyle(.secondary)
                    Text(certificate.shortFingerprint).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).help(certificate.longFingerprint)
                }
            }
            .font(.system(size: 12))
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Kea then takes only this exact certificate for this server. If it ever changes, Kea stops and asks again.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Trust This Certificate") { model.trust(certificate) }.buttonStyle(BarButtonStyle()).fixedSize()
            }
            .padding(.top, 2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 0) {
            Text(label).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: model.isOther ? 140 : 130, alignment: .leading)
            content().font(.system(size: 13))
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
    }

    private func server(_ label: String, host: Binding<String>, port: Binding<String>, wire: Binding<MailWire>, incoming: Bool, prompt: String) -> some View {
        row(label) {
            TextField("", text: host, prompt: Text(prompt)).textFieldStyle(.plain).focused($focus, equals: incoming ? .imap : .smtp)
            TextField("", text: port, prompt: Text("Port")).textFieldStyle(.plain).frame(width: 46).multilineTextAlignment(.trailing)
            Picker("", selection: wire) {
                Text("SSL (recommended)").tag(MailWire.tls)
                Text("STARTTLS").tag(MailWire.startTLS)
                Text("None").tag(MailWire.open)
            }
            .labelsHidden().fixedSize().padding(.leading, 8)
            .help("How the line to the server is locked. Pick None only for a server that has no encryption at all.")
            .onChange(of: wire.wrappedValue) { old, new in
                model.securityChanged(incoming: incoming, from: old, to: new)
                if new != .open, model.imapWire != .open, model.smtpWire != .open { model.agreedToOpen = false }
            }
        }
    }

    // MARK: Waiting for the provider's page

    private var waiting: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Waiting for \(providerName). When you are done there, Kea brings you back here.").font(.system(size: 13)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
