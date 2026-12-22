import Foundation

/// Sends mail over one line to an SMTP server.
///
/// Make it with a line (a real `NetMailLink`, or a scripted one in tests), then call
/// `send(from:to:message:)`. That one call says hello, turns encryption on when the line needs it,
/// signs in with the sign-in given at the start, and hands the message over. The steps can also be
/// called one by one.
///
/// One step at a time: a second call while one is running is refused, not mixed in.
public actor SMTPClient {
    public nonisolated let host: String
    public nonisolated let port: Int
    public nonisolated let security: NetSecurity
    /// The name we give in EHLO. The default says nothing about this Mac.
    public nonisolated let clientName: String

    /// The server's first words. Nil until `hello()` has run.
    public private(set) var greeting: SMTPReply?
    /// What the server offers. Read again after STARTTLS, since servers often offer more then.
    public private(set) var capabilities = SMTPCapabilities()
    public private(set) var isEncrypted: Bool
    public private(set) var isSignedIn = false

    let link: any MailLink
    let reader: MailReader
    var pendingSignIn: SMTPSignIn?
    private var saidHello = false
    private var closed = false
    private var busy = false
    /// On a line the person allowed to be open: switch encryption on anyway when the server offers it.
    private let upgradeWhenOffered: Bool

    /// - Parameters:
    ///   - link: an open line to the server. This client owns it from now on and closes it.
    ///   - host: the server's name. Also used inside the OAUTHBEARER sign-in.
    ///   - security: how `link` was opened. With `.startTLS` the client upgrades the line before
    ///     anything else, and gives up when the server does not offer that. It never falls back to
    ///     an open line.
    ///     With `.open` it upgrades when the server offers it, and goes on in the open when it does not.
    ///   - signIn: used by `send` when the line is not signed in yet.
    ///   - upgradeWhenOffered: false leaves an `.open` line as it is, for a server whose offer of
    ///     encryption does not work.
    public init(link: any MailLink, host: String, port: Int, security: NetSecurity,
                signIn: SMTPSignIn? = nil, clientName: String = "[127.0.0.1]", upgradeWhenOffered: Bool = true) {
        self.upgradeWhenOffered = upgradeWhenOffered
        self.link = link
        self.reader = MailReader(link)
        self.host = host
        self.port = port
        self.security = security
        self.pendingSignIn = signIn
        self.isEncrypted = security == .tls
        let safe = !clientName.isEmpty && clientName.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7F }
        self.clientName = safe ? clientName : "[127.0.0.1]"
    }

    // MARK: - Steps

    /// Reads the greeting, says EHLO (or the old HELO when the server does not know EHLO), and with
    /// `.startTLS` turns encryption on and says EHLO again. Calling it twice does nothing the second time.
    @discardableResult
    public func hello() async throws -> SMTPCapabilities {
        try enter()
        defer { leave() }
        try await helloIfNeeded()
        return capabilities
    }

    /// Hands one message to the server.
    ///
    /// - Parameters:
    ///   - from: the sender's address, without angle brackets. Empty means "no sender" (a bounce).
    ///   - to: every address the message goes to, Cc and Bcc included.
    ///   - message: the whole message, headers and body. Line ends are fixed to CRLF and lines that
    ///     start with a dot are escaped on the way out.
    ///   - allowPartial: false (the default) sends nothing when the server refuses any address, and
    ///     throws with the list. True sends to the rest and reports the refused ones in the receipt.
    public func send(from: String, to: [String], message: Data, allowPartial: Bool = false) async throws -> SMTPReceipt {
        try enter()
        defer { leave() }

        var people: [String] = []
        for address in to where !people.contains(address) { people.append(address) }
        guard !people.isEmpty else { throw SMTPError(.badAddress, "The message has nobody to go to.") }
        if !from.isEmpty { try Self.checkAddress(from) }
        for address in people { try Self.checkAddress(address) }

        try await helloIfNeeded()
        if let pendingSignIn, !isSignedIn { try await authenticate(pendingSignIn) }

        let needsUTF8 = ([from] + people).contains { !$0.allSatisfy(\.isASCII) }
        if needsUTF8, !capabilities.smtpUTF8 {
            throw SMTPError(.badAddress, "The mail server \(host) cannot send to or from addresses with letters outside plain English.")
        }
        let wire = Self.wireBody(message)
        if let limit = capabilities.size, limit > 0, wire.size > limit {
            throw SMTPError(.tooBig, "The message is \(Self.megabytes(wire.size)) but \(host) takes at most \(Self.megabytes(limit)).")
        }

        var mail = "MAIL FROM:<\(from)>"
        if capabilities.size != nil { mail += " SIZE=\(wire.size)" }
        if capabilities.eightBitMIME, message.contains(where: { $0 >= 0x80 }) { mail += " BODY=8BITMIME" }
        if needsUTF8 { mail += " SMTPUTF8" }
        let sender = try await command(mail)
        guard sender.code == 250 else {
            throw SMTPError(.refused, "The mail server did not take the sender address \(from).", reply: sender)
        }

        var accepted: [String] = []
        var refused: [SMTPReceipt.Refusal] = []
        for address in people {
            let answer = try await command("RCPT TO:<\(address)>")
            if answer.isGood { accepted.append(address) } else { refused.append(.init(address: address, reply: answer)) }
        }
        if !refused.isEmpty, !allowPartial || accepted.isEmpty {
            _ = try? await command("RSET")
            let words = refused.count == 1 ? "The mail server refused one address, so nothing was sent."
                                           : "The mail server refused \(refused.count) addresses, so nothing was sent."
            throw SMTPError(.recipientsRefused, words, refused: refused)
        }

        let go = try await command("DATA")
        guard go.code == 354 else {
            _ = try? await command("RSET")
            throw SMTPError(.refused, "The mail server did not take the message.", reply: go)
        }
        var start = 0
        while start < wire.data.count {
            let end = min(start + 64 * 1024, wire.data.count)
            try await write(wire.data.subdata(in: start..<end))
            start = end
        }
        let done = try await readReply()
        guard done.code == 250 else {
            throw SMTPError(.refused, "The mail server did not take the message.", reply: done)
        }
        return SMTPReceipt(accepted: accepted, refused: refused, reply: done)
    }

    /// Drops a half-finished send on the server's side.
    public func reset() async throws {
        try enter()
        defer { leave() }
        try await helloIfNeeded()
        let answer = try await command("RSET")
        guard answer.isGood else { throw SMTPError(.refused, "The mail server did not start over.", reply: answer) }
    }

    /// Says goodbye and closes the line. Safe to call more than once; it never fails.
    public func quit() async {
        guard !closed else { return }
        if saidHello, !busy {
            busy = true
            _ = try? await command("QUIT")
            busy = false
        }
        shutDown()
    }

    /// Closes the line without saying goodbye.
    public func close() { shutDown() }

    /// Opens a real line, sends one message and says goodbye.
    public static func sendOnce(host: String, port: Int, security: NetSecurity, signIn: SMTPSignIn?,
                                from: String, to: [String], message: Data) async throws -> SMTPReceipt {
        let link: NetMailLink
        do {
            link = try await NetMailLink.open(host: host, port: port, security: security)
        } catch {
            throw SMTPError(.lineClosed, (error as? MailLinkError)?.message ?? error.localizedDescription)
        }
        let client = SMTPClient(link: link, host: host, port: port, security: security, signIn: signIn)
        do {
            let receipt = try await client.send(from: from, to: to, message: message)
            await client.quit()
            return receipt
        } catch {
            await client.quit()
            throw error
        }
    }

    // MARK: - Inside (also used by the sign-in file)

    func enter() throws {
        guard !closed else { throw SMTPError(.notReady, "The line to \(host) is closed. Open a new one.") }
        guard !busy else { throw SMTPError(.notReady, "The line to \(host) is busy with another step.") }
        busy = true
    }

    func leave() { busy = false }

    func helloIfNeeded() async throws {
        guard !saidHello else { return }
        do {
            let first = try await readReply()
            guard first.code == 220 else {
                throw SMTPError(.refused, "The mail server \(host) is not taking mail right now.", reply: first)
            }
            greeting = first
            try await sayEHLO()
            if security == .startTLS {
                guard capabilities.startTLS else {
                    throw SMTPError(.noEncryption, "The mail server \(host) does not offer encryption on port \(port), so nothing was sent.")
                }
                let go = try await command("STARTTLS")
                guard go.code == 220 else {
                    throw SMTPError(.noEncryption, "The mail server \(host) would not turn encryption on, so nothing was sent.", reply: go)
                }
                do { try await link.startTLS() } catch { throw lineFailure(error) }
                // Whatever came in the open after "go ahead" must never be read as part of the private talk.
                reader.forget()
                isEncrypted = true
                capabilities = SMTPCapabilities()
                try await sayEHLO()
            } else if security == .open, upgradeWhenOffered, capabilities.startTLS {
                // The person allowed an open line to this server. It offers encryption after all, so take it.
                let go = try await command("STARTTLS")
                if go.code == 220 {
                    do {
                        try await link.startTLS()
                        reader.forget()
                        isEncrypted = true
                        capabilities = SMTPCapabilities()
                        try await sayEHLO()
                    } catch {
                        // Offered, but it does not work (often a certificate the Mac does not know).
                        // This line is spent; the caller opens a new one and leaves it open.
                        throw MailUpgradeFailed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                    }
                }
            }
            saidHello = true
        } catch {
            shutDown()   // a line that failed its hello is no use for anything else
            throw error
        }
    }

    private func sayEHLO() async throws {
        let answer = try await command("EHLO \(clientName)")
        if answer.code == 250 {
            capabilities = SMTPCapabilities(ehlo: answer)
            return
        }
        guard answer.isPermanent, answer.code != 554 else {
            throw SMTPError(.refused, "The mail server \(host) did not take our hello.", reply: answer)
        }
        // A very old server: it only knows HELO and offers no extras.
        let old = try await command("HELO \(clientName)")
        guard old.code == 250 else {
            throw SMTPError(.refused, "The mail server \(host) did not take our hello.", reply: old)
        }
        capabilities = SMTPCapabilities()
        capabilities.serverName = old.lines.first.map { String($0.prefix { $0 != " " }) } ?? ""
    }

    /// Sends one command line and reads the answer.
    func command(_ line: String) async throws -> SMTPReply {
        // Looked at piece by piece: to Swift a CR and an LF together are one character, and a check of
        // whole characters would let them through.
        guard !line.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) else {
            throw SMTPError(.badAddress, "A line for the mail server had a line break in it, so it was not sent.")
        }
        try await write(Data((line + "\r\n").utf8))
        return try await readReply()
    }

    func write(_ data: Data) async throws {
        do { try await link.write(data) } catch { throw lineFailure(error) }
    }

    /// Reads one whole answer, however many lines it has.
    func readReply() async throws -> SMTPReply {
        var code: Int?
        var lines: [String] = []
        while true {
            let raw: Data
            do { raw = try await reader.line() } catch { throw lineFailure(error) }
            guard let part = SMTPReply.split(raw), code == nil || code == part.code, lines.count < 500 else {
                shutDown()
                let seen = String(decoding: raw.prefix(120), as: UTF8.self)
                throw SMTPError(.badReply, "\(host) (port \(port)) does not talk like a mail server. It said: \(seen)")
            }
            code = part.code
            lines.append(part.text)
            if !part.more { return SMTPReply(code: part.code, lines: lines) }
        }
    }

    func markSignedIn() {
        isSignedIn = true
    }

    private func lineFailure(_ error: Error) -> SMTPError {
        shutDown()
        if let known = error as? SMTPError { return known }
        return SMTPError(.lineClosed, (error as? MailLinkError)?.message ?? error.localizedDescription)
    }

    private func shutDown() {
        guard !closed else { return }
        closed = true
        link.close()
    }

    // MARK: - Pure helpers

    /// An address goes inside `<...>` on a command line, so it must not hold anything that could end
    /// that line or the brackets early.
    static func checkAddress(_ address: String) throws {
        let bad = address.unicodeScalars.contains { $0.value <= 0x20 || $0.value == 0x7F || $0 == "<" || $0 == ">" }
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard !bad, parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }), address.utf8.count <= 320 else {
            let shown = String(address.unicodeScalars.filter { $0.value > 0x20 && $0.value != 0x7F }.prefix(80))
            throw SMTPError(.badAddress, "\"\(shown)\" is not an address mail can be sent to.")
        }
    }

    /// The message as it goes on the line: every line ends in CRLF, a line that starts with a dot gets
    /// one more dot, and a line with only a dot ends it. `size` is what the SIZE rule counts: the
    /// message with fixed line ends, without the extra dots and the ending.
    static func wireBody(_ message: Data) -> (data: Data, size: Int) {
        var out = Data()
        out.reserveCapacity(message.count + message.count / 32 + 8)
        var extraDots = 0
        var atLineStart = true
        message.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var index = 0
            while index < bytes.count {
                let byte = bytes[index]
                if byte == 0x0D || byte == 0x0A {
                    if byte == 0x0D, index + 1 < bytes.count, bytes[index + 1] == 0x0A { index += 1 }
                    out.append(0x0D)
                    out.append(0x0A)
                    atLineStart = true
                } else {
                    if atLineStart, byte == 0x2E {
                        out.append(0x2E)
                        extraDots += 1
                    }
                    out.append(byte)
                    atLineStart = false
                }
                index += 1
            }
        }
        if !atLineStart {
            out.append(0x0D)
            out.append(0x0A)
        }
        let size = out.count - extraDots
        out.append(contentsOf: [0x2E, 0x0D, 0x0A])
        return (out, size)
    }

    private static func megabytes(_ bytes: Int) -> String {
        bytes < 1_000_000 ? "\(max(1, bytes / 1000)) KB" : String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }
}
