import Foundation

/// One account's tie to its servers, whatever kind they are (IMAP, POP or JMAP). The Mail area only knows this.
public protocol MailServing: Actor {
    /// Gets what is new, then keeps looking for news until `stop`.
    func start()
    /// The Mac woke up or the network changed: start afresh.
    func kick() async
    func stop() async
    /// Asks the server for news now.
    func sync() async
    /// One step of the slow walk through the mail from before the first visit, the newest first.
    ///
    /// The lists of every folder come before the text of any mail, so all the mail can be seen and found by
    /// name at once. On the way, old mail that is here is checked against the server: what was read or removed
    /// somewhere else.
    /// - Parameters:
    ///   - count: the most mails one step lists, or fetches the text of.
    ///   - take: bring in old mail that is not here yet. Without it only what is here is checked.
    ///   - texts: fetch the text of old mail too. Without it only the lists grow (the day's share of the
    ///     line is used up).
    func walkOld(count: Int, take: Bool, texts: Bool) async -> MailOldStep
    /// Makes sure a mail's body is on this Mac.
    func body(for id: Int64) async throws
    /// Tells the server what was done on this Mac.
    func flush() async
    func send(_ out: MailOutgoing) async throws
}

/// What one step of the walk through old mail did.
public struct MailOldStep: Equatable, Sendable {
    /// Mails that are in the lists now.
    public var listed = 0
    /// Mails whose text came.
    public var texts = 0
    /// How much came over the line for those texts, in bytes.
    public var bytes = 0
    /// More waits on the server, or is left to check.
    public var more = false
    /// The server could not be asked. Worth another try later.
    public var failed = false
    /// Inbox mail that is new in the lists, or got its text: the groups have to look at it.
    public var inbox: [Int64] = []

    public init(listed: Int = 0, texts: Int = 0, bytes: Int = 0, more: Bool = false, failed: Bool = false, inbox: [Int64] = []) {
        self.listed = listed
        self.texts = texts
        self.bytes = bytes
        self.more = more
        self.failed = failed
        self.inbox = inbox
    }
}

/// Where the walk through a folder's old mail stands on a server that numbers its mail (IMAP).
///
/// The walk goes through a folder from its newest mail down, a stretch of numbers at a time. It learns which
/// mail is on the server and not here, and which is here and gone from the server.
public struct MailOldWalk: Equatable, Sendable {
    /// How many numbers one look at the server covers.
    public static let stretch: UInt32 = 5000

    /// Mail the server has and this Mac has not, the newest last.
    public private(set) var waiting: [UInt32] = []
    /// Every number from here up was looked at in this round.
    public private(set) var below: UInt32
    /// Mail that is not here is noted on this round, to be fetched.
    public private(set) var takes: Bool
    /// When the round came to its end.
    public var endedAt: Date?

    /// - Parameter top: the highest number the folder has on this Mac. The walk goes down from it.
    public init(top: UInt32, takes: Bool) {
        below = top < .max ? top + 1 : top
        self.takes = takes
    }

    /// Nothing is left to look at and nothing waits to be fetched.
    public var isDone: Bool { waiting.isEmpty && below <= 1 }

    /// The next stretch of numbers to ask the server about, or nil at the end.
    public var next: ClosedRange<UInt32>? {
        guard below > 1 else { return nil }
        return (below > Self.stretch ? below - Self.stretch : 1)...(below - 1)
    }

    /// The server said which mail it has in a stretch.
    /// - Parameter held: the mail of this folder that is on this Mac.
    /// - Returns: mail that is here and no longer on the server.
    public mutating func looked(at range: ClosedRange<UInt32>, alive: [UInt32], held: [UInt32]) -> [UInt32] {
        let there = Set(alive.filter { range.contains($0) })
        let here = Set(held.filter { range.contains($0) })
        if takes { waiting = (waiting + there.subtracting(here)).sorted() }
        below = min(below, range.lowerBound)
        return here.subtracting(there).sorted()
    }

    /// Hands out the newest mail that waits, to fetch now.
    public mutating func take(_ count: Int) -> [UInt32] {
        let taken = Array(waiting.suffix(max(0, count)))
        waiting.removeLast(taken.count)
        return taken
    }

    /// Old mail is no longer wanted: what waited is dropped, and the rest of the round only checks.
    public mutating func stopTaking() {
        waiting = []
        takes = false
    }
}

/// Sending mail through an account's SMTP server. IMAP and POP accounts send the same way.
public enum MailSending {
    /// Opens a line to the sending server and signs in the way the account needs.
    /// - Parameter reached: called when the server has answered and the line is as private as it gets,
    ///   before the sign-in.
    static func open(_ account: MailAccount, secret: MailSecret, link: MailSession.LinkMaker, use: MailSession.LinkUse = .send,
                     reached: (@Sendable (_ encrypted: Bool) async -> Void)? = nil) async throws -> (client: SMTPClient, signedIn: Bool) {
        var upgrade = true
        while true {
            let line = try await link(account.smtpHost, account.smtpPort, account.smtpWire, use)
            let client = SMTPClient(link: line, host: account.smtpHost, port: account.smtpPort, security: account.smtpWire,
                                    upgradeWhenOffered: upgrade)
            do {
                _ = try await client.hello()
                await reached?(await client.isEncrypted)
                return (client, try await signIn(client, account: account, secret: secret))
            } catch is MailUpgradeFailed where upgrade {
                // The server offered encryption on a line the person allowed to be open, and it did not
                // work. Once more on a new line, left as it is.
                await client.close()
                upgrade = false
            } catch {
                await client.close()
                throw error
            }
        }
    }

    /// - Returns: false when the server asks for no sign-in, so none was done.
    private static func signIn(_ client: SMTPClient, account: MailAccount, secret: MailSecret) async throws -> Bool {
        switch account.signIn {
        case .password:
            guard account.smtpSignsIn, !secret.sendPassword.isEmpty else { return false }
            // A server that offers no sign-in at all has nothing to take a password with. Whether it
            // sends the mail anyway is its own choice, and its answer says so.
            if await client.capabilities.auth.isEmpty { return false }
            try await client.signIn(.password(user: account.sendUser, password: secret.sendPassword))
        case .google, .microsoft, .fastmail:
            try await client.signIn(.token(user: account.user, token: secret.accessToken))
        }
        return true
    }

    /// Sends one mail and says goodbye.
    public static func send(_ out: MailOutgoing, account: MailAccount, secret: MailSecret, link: MailSession.LinkMaker) async throws {
        let client = try await open(account, secret: secret, link: link).client
        do {
            _ = try await client.send(from: out.sender, to: out.recipients, message: out.raw)
            await client.quit()
        } catch {
            await client.close()
            throw error
        }
    }
}

/// One step of trying an account's servers.
public struct MailCheckStep: Equatable, Sendable, Identifiable {
    public enum State: Equatable, Sendable {
        case ok
        case failed
        /// An earlier step failed, so this one was not tried.
        case notTried
    }

    /// "in.reach", "in.signin", "out.reach", "out.signin".
    public var id: String
    public var state: State
    public var words: String

    public init(id: String, state: State, words: String) {
        self.id = id
        self.state = state
        self.words = words
    }
}

/// Another setting the test found working, to offer with one click.
public struct MailCheckHint: Equatable, Sendable {
    /// True for the server mail comes from, false for the sending server.
    public var incoming: Bool
    public var port: Int
    public var wire: MailWire
    public var words: String
    /// The button's words.
    public var action: String

    public init(incoming: Bool, port: Int, wire: MailWire, words: String, action: String) {
        self.incoming = incoming
        self.port = port
        self.wire = wire
        self.words = words
        self.action = action
    }
}

/// What trying an account's servers found, step by step.
public struct MailCheckReport: Equatable, Sendable {
    public var steps: [MailCheckStep] = []
    /// The server did not take the name and password (and it was not, say, the network).
    public var signInRefused = false
    public var hint: MailCheckHint?
    /// A server showed a certificate the Mac does not know. The person may look at it and trust it.
    public var certificate: MailCertificate?
    public var ok: Bool { !steps.isEmpty && steps.allSatisfy { $0.state == .ok } }

    public init(steps: [MailCheckStep] = [], signInRefused: Bool = false, hint: MailCheckHint? = nil, certificate: MailCertificate? = nil) {
        self.steps = steps
        self.signInRefused = signInRefused
        self.hint = hint
        self.certificate = certificate
    }
}

/// Tries an account before it is saved: reach the server, sign in, reach the sending server, sign in there.
/// It says which step broke, and looks for the setting that would have worked.
public enum MailCheck {
    public static func run(_ account: MailAccount, secret: MailSecret, link: MailSession.LinkMaker, hints: Bool = true,
                           step: (@Sendable (MailCheckReport) -> Void)? = nil) async -> MailCheckReport {
        var report = MailCheckReport()
        func note(_ id: String, _ state: MailCheckStep.State, _ words: String) {
            report.steps.removeAll { $0.id == id }
            report.steps.append(MailCheckStep(id: id, state: state, words: words))
            step?(report)
        }

        // Getting mail
        let kind = account.isPOP ? "POP" : "IMAP"
        let reachedIn = Flag()
        // Certificates refused on earlier tries are not this try's.
        _ = MailTrust.shared.takeRefused(host: account.imapHost, port: account.imapPort)
        _ = MailTrust.shared.takeRefused(host: account.smtpHost, port: account.smtpPort)
        do {
            if account.isPOP {
                guard !secret.password.isEmpty else { throw MailSignInError("No password was given.") }
                let opened = try await POPSession.open(account, password: secret.password, link: link) { encrypted in
                    await reachedIn.set(encrypted)
                }
                await opened.client.quit()
                let encrypted = await reachedIn.encrypted
                note("in.reach", .ok, reachWords("Incoming server", port: account.imapPort, wire: account.imapWire, encrypted: encrypted))
                if encrypted {
                    note("in.signin", .ok, "Signed in")
                } else if opened.way == .cramMD5 || opened.way == .apop {
                    note("in.signin", .ok, "Signed in. Only a fingerprint of the password crossed the line (\(opened.way.rawValue)).")
                } else {
                    note("in.signin", .ok, "Signed in. The password crossed the line in the open.")
                }
            } else {
                let opened = try await MailSession.open(account, secret: secret, link: link, use: .work) { encrypted in
                    await reachedIn.set(encrypted)
                }
                _ = try await opened.client.list()
                await opened.client.logout()
                let encrypted = await reachedIn.encrypted
                note("in.reach", .ok, reachWords("Incoming server", port: account.imapPort, wire: account.imapWire, encrypted: encrypted))
                note("in.signin", .ok, encrypted || account.signIn != .password ? "Signed in" : "Signed in. The password crossed the line in the open.")
            }
        } catch {
            let words = MailSession.words(error)
            report.certificate = MailTrust.shared.takeRefused(host: account.imapHost, port: account.imapPort)
            if report.certificate != nil {
                // The server is there, and its certificate is the question. No other port is looked for.
                note("in.reach", .failed, words)
                note("in.signin", .notTried, "Sign in to get mail: not tried yet")
            } else if await reachedIn.wasSet {
                note("in.reach", .ok, reachWords("Incoming server", port: account.imapPort, wire: account.imapWire, encrypted: await reachedIn.encrypted))
                note("in.signin", .failed, words)
                report.signInRefused = (error as? IMAPError)?.kind == .signIn || (error as? POPError)?.kind == .signIn || error is MailSignInError
            } else {
                note("in.reach", .failed, words)
                note("in.signin", .notTried, "Sign in to get mail: not tried yet")
                if hints { report.hint = await incomingHint(account, link: link, kind: kind) }
            }
            note("out.reach", .notTried, "Outgoing server: not tried yet")
            note("out.signin", .notTried, "Sign in to send: not tried yet")
            return report
        }

        // Sending
        let reachedOut = Flag()
        do {
            let opened = try await MailSending.open(account, secret: secret, link: link) { encrypted in await reachedOut.set(encrypted) }
            var words = "Signed in to send"
            if !opened.signedIn {
                // No sign-in was done. Ask the server whether it takes mail from this address as it is.
                try SMTPClient.checkAddress(account.address)
                let from = try await opened.client.command("MAIL FROM:<\(account.address)>")
                guard from.code == 250 else {
                    throw SMTPError(.signInFailed, "The sending server wants a sign-in, and offers none on this line.", reply: from)
                }
                _ = try? await opened.client.command("RSET")
                words = "The sending server asks for no sign-in"
            } else if !(await reachedOut.encrypted) {
                words = "Signed in to send. The line is not encrypted."
            }
            await opened.client.quit()
            note("out.reach", .ok, reachWords("Outgoing server", port: account.smtpPort, wire: account.smtpWire, encrypted: await reachedOut.encrypted))
            note("out.signin", .ok, words)
        } catch {
            let words = MailSession.words(error)
            report.certificate = MailTrust.shared.takeRefused(host: account.smtpHost, port: account.smtpPort)
            if report.certificate != nil {
                note("out.reach", .failed, words)
                note("out.signin", .notTried, "Sign in to send: not tried yet")
            } else if await reachedOut.wasSet {
                note("out.reach", .ok, reachWords("Outgoing server", port: account.smtpPort, wire: account.smtpWire, encrypted: await reachedOut.encrypted))
                note("out.signin", .failed, words)
            } else {
                note("out.reach", .failed, words)
                note("out.signin", .notTried, "Sign in to send: not tried yet")
                if hints { report.hint = await outgoingHint(account, link: link) }
            }
        }
        return report
    }

    private actor Flag {
        var wasSet = false
        var encrypted = false
        func set(_ encrypted: Bool) { wasSet = true; self.encrypted = encrypted }
    }

    private static func reachWords(_ who: String, port: Int, wire: MailWire, encrypted: Bool) -> String {
        switch wire {
        case .tls: "\(who) answered on \(port) with SSL"
        case .startTLS: "\(who) answered on \(port) with STARTTLS"
        case .plain, .open: encrypted ? "\(who) answered on \(port) and switched encryption on by itself" : "\(who) answered on \(port), with no encryption"
        }
    }

    // MARK: Looking for the setting that works

    /// What a server on one port turned out to be.
    private enum Found { case nothing, encrypted, open }

    /// Asks one port whether a mail server is there, and whether it can encrypt. Nothing is signed in.
    private static func probe(host: String, port: Int, wire: MailWire, link: MailSession.LinkMaker,
                              _ offersTLS: @Sendable (MailLink) async -> Bool) async -> Found {
        // A port that encrypts from the first byte either shakes hands or it does not.
        if wire == .tls {
            guard let line = try? await link(host, port, .tls, .probe) else { return .nothing }
            line.close()
            return .encrypted
        }
        guard let line = try? await link(host, port, .open, .probe) else { return .nothing }
        let can = await offersTLS(line)
        line.close()
        return can ? .encrypted : .open
    }

    private static func incomingHint(_ account: MailAccount, link: MailSession.LinkMaker, kind: String) async -> MailCheckHint? {
        let host = account.imapHost
        let sslPort = account.isPOP ? 995 : 993, plainPort = account.isPOP ? 110 : 143
        let isPOP = account.isPOP
        if account.imapPort != sslPort || account.imapWire != .tls,
           await probe(host: host, port: sslPort, wire: .tls, link: link, { _ in true }) == .encrypted {
            return MailCheckHint(incoming: true, port: sslPort, wire: .tls, words: "The server answers on \(sslPort) with SSL.", action: "Use \(sslPort) with SSL")
        }
        guard account.imapPort != plainPort || account.imapWire == .tls else { return nil }
        let found = await probe(host: host, port: plainPort, wire: .open, link: link) { line in
            if isPOP {
                let client = POPClient(line, host: host, encrypted: false)
                guard (try? await client.start()) != nil else { return false }
                return await client.offers("STLS")
            }
            let client = IMAPClient(line)
            guard (try? await client.start()) != nil else { return false }
            return await client.has("STARTTLS")
        }
        switch found {
        case .nothing: return nil
        case .encrypted:
            return MailCheckHint(incoming: true, port: plainPort, wire: .startTLS, words: "The server answers on \(plainPort) and offers STARTTLS.",
                                 action: "Use \(plainPort) with STARTTLS")
        case .open:
            return MailCheckHint(incoming: true, port: plainPort, wire: .open,
                                 words: "The \(kind) server answers on \(plainPort), but it has no encryption at all. Your password and your mail would travel in the open.",
                                 action: "Use \(plainPort) with None")
        }
    }

    private static func outgoingHint(_ account: MailAccount, link: MailSession.LinkMaker) async -> MailCheckHint? {
        let host = account.smtpHost
        if account.smtpPort != 465 || account.smtpWire != .tls,
           await probe(host: host, port: 465, wire: .tls, link: link, { _ in true }) == .encrypted {
            return MailCheckHint(incoming: false, port: 465, wire: .tls, words: "The sending server answers on 465 with SSL.", action: "Use 465 with SSL")
        }
        for port in [587, 25] where account.smtpPort != port || account.smtpWire == .tls {
            let found = await probe(host: host, port: port, wire: .open, link: link) { line in
                let client = SMTPClient(link: line, host: host, port: port, security: .plain, upgradeWhenOffered: false)
                guard let offer = try? await client.hello() else { return false }
                return offer.startTLS
            }
            switch found {
            case .nothing: continue
            case .encrypted:
                return MailCheckHint(incoming: false, port: port, wire: .startTLS, words: "The sending server answers on \(port) and offers STARTTLS.",
                                     action: "Use \(port) with STARTTLS")
            case .open:
                return MailCheckHint(incoming: false, port: port, wire: .open,
                                     words: "The sending server answers on \(port), but it has no encryption at all. Your password and your mail would travel in the open.",
                                     action: "Use \(port) with None")
            }
        }
        return nil
    }

    // MARK: Find Settings

    /// One server that answered, and how.
    public struct FoundServer: Equatable, Sendable {
        public var host: String
        public var port: Int
        public var wire: MailWire
        public init(host: String, port: Int, wire: MailWire) {
            self.host = host
            self.port = port
            self.wire = wire
        }
    }

    public struct FoundSettings: Equatable, Sendable {
        public var incoming: FoundServer?
        public var outgoing: FoundServer?
        public init(incoming: FoundServer? = nil, outgoing: FoundServer? = nil) {
            self.incoming = incoming
            self.outgoing = outgoing
        }

        /// What was found, in a sentence.
        public func words(pop: Bool) -> String {
            func say(_ server: FoundServer) -> String {
                switch server.wire {
                case .tls: "\(server.host) on \(server.port) with SSL"
                case .startTLS: "\(server.host) on \(server.port) with STARTTLS"
                case .plain, .open: "\(server.host) on \(server.port) with no encryption"
                }
            }
            let kind = pop ? "POP" : "IMAP"
            switch (incoming, outgoing) {
            case (let i?, let o?): return "Found \(kind) at \(say(i)), and sending at \(say(o))."
            case (let i?, nil): return "Found \(kind) at \(say(i)). No sending server answered under the usual names."
            case (nil, let o?): return "No \(kind) server answered under the usual names. Sending was found at \(say(o))."
            case (nil, nil): return "No mail server answered under the usual names for this address. Ask your mail host for the server names."
            }
        }
    }

    /// The server names mail hosts usually give, most likely first.
    static func usualHosts(domain: String, incoming: Bool, pop: Bool) -> [String] {
        let first = incoming ? (pop ? ["pop", "pop3", "mail"] : ["imap", "mail"]) : ["smtp", "mail"]
        return first.map { "\($0).\(domain)" } + [domain]
    }

    /// Looks for the servers of a mail address under the usual names and ports of its own domain: with SSL
    /// first, then STARTTLS, and a server with no encryption only when nothing better answers. It only knocks:
    /// nothing is signed in and no address or password is sent anywhere.
    public static func find(domain: String, pop: Bool, link: @escaping MailSession.LinkMaker) async -> FoundSettings {
        let domain = domain.lowercased().trimmingCharacters(in: .whitespaces)
        guard !domain.isEmpty, domain.contains("."), !domain.contains(" ") else { return FoundSettings() }
        async let incoming = findOne(hosts: usualHosts(domain: domain, incoming: true, pop: pop), sslPorts: [pop ? 995 : 993],
                                     plainPorts: [pop ? 110 : 143], link: link) { host, port, line in
            if pop {
                let client = POPClient(line, host: host, encrypted: false)
                guard (try? await client.start()) != nil else { return nil }
                return await client.offers("STLS")
            }
            let client = IMAPClient(line)
            guard (try? await client.start()) != nil else { return nil }
            return await client.has("STARTTLS")
        }
        async let outgoing = findOne(hosts: usualHosts(domain: domain, incoming: false, pop: pop), sslPorts: [465],
                                     plainPorts: [587, 25], link: link) { host, port, line in
            let client = SMTPClient(link: line, host: host, port: port, security: .plain, upgradeWhenOffered: false)
            guard let offer = try? await client.hello() else { return nil }
            return offer.startTLS
        }
        return FoundSettings(incoming: await incoming, outgoing: await outgoing)
    }

    /// Tries every usual name at once and takes the best answer: SSL before STARTTLS before none, and among
    /// equals the name that comes first in the list.
    private static func findOne(hosts: [String], sslPorts: [Int], plainPorts: [Int], link: @escaping MailSession.LinkMaker,
                                _ speaks: @escaping @Sendable (String, Int, MailLink) async -> Bool?) async -> FoundServer? {
        var tries: [(rank: Int, server: FoundServer)] = []
        for (h, host) in hosts.enumerated() {
            for port in sslPorts { tries.append((h, FoundServer(host: host, port: port, wire: .tls))) }
            for (p, port) in plainPorts.enumerated() { tries.append((1000 + p * 100 + h, FoundServer(host: host, port: port, wire: .open))) }
        }
        let answers = await withTaskGroup(of: (Int, FoundServer)?.self) { group -> [(Int, FoundServer)] in
            for attempt in tries {
                group.addTask {
                    let server = attempt.server
                    if server.wire == .tls {
                        guard let line = try? await link(server.host, server.port, .tls, .probe) else { return nil }
                        line.close()
                        return (attempt.rank, server)
                    }
                    guard let line = try? await link(server.host, server.port, .open, .probe) else { return nil }
                    let offers = await speaks(server.host, server.port, line)
                    line.close()
                    // Not a mail server of the kind asked for.
                    guard let offers else { return nil }
                    // A server that can encrypt ranks before every server that cannot.
                    return (attempt.rank + (offers ? 0 : 10_000), FoundServer(host: server.host, port: server.port, wire: offers ? .startTLS : .open))
                }
            }
            var all: [(Int, FoundServer)] = []
            for await answer in group { if let answer { all.append(answer) } }
            return all
        }
        return answers.min { $0.0 < $1.0 }?.1
    }
}
