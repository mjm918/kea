import Foundation

/// A piece of a command to send.
enum IMAPArg: Sendable {
    /// Sent as it is.
    case raw(String)
    /// Sent in quotes, or as a counted block when quotes cannot carry it.
    case string(String)
    /// Sent as a counted block.
    case literal(Data)
}

/// What a finished command gave.
struct IMAPOutcome: Sendable {
    /// The untagged data the command asked for.
    var data: [IMAPData] = []
    /// Untagged OK, NO and BAD lines that came along.
    var notes: [IMAPStatusLine] = []
    /// The line that ended the command.
    var done = IMAPStatusLine(tag: nil, kind: .ok, code: nil, text: "")

    /// A bracket code by name, from the last line first, then from the notes.
    func code(_ name: String) -> IMAPCode? {
        if let code = done.code, code.name == name { return code }
        return notes.last(where: { $0.code?.name == name })?.code
    }
}

/// Talks IMAP to one mail server over a `MailLink`. One command runs at a time; a second one waits its turn.
///
/// Call `start()` first, sign in, then work. Names of mailboxes are always the raw ones (`IMAPMailbox.rawName`).
public actor IMAPClient {
    let link: MailLink
    let reader: MailReader
    /// The biggest counted block the client will take from the server, so a hostile one cannot fill the memory.
    let longestLiteral: Int

    /// What the server says it can do, in capitals: `IDLE`, `MOVE`, `AUTH=XOAUTH2`.
    public private(set) var capabilities: Set<String> = []
    /// Goes up every time the server tells its capabilities anew.
    var capabilityStamp = 0

    private var events: [IMAPEvent] = []
    /// While IDLE runs, what the server tells goes here and not into `events`.
    var idleEvents: [IMAPEvent]?
    /// True while IDLE waits and DONE was not sent yet.
    var idleOpen = false
    /// The `idle` call that is on the line right now.
    var idleTicket: IMAPIdleTicket?

    private var tagNumber = 0
    /// Why the line can no longer be used. Nil while all is well.
    private(set) var broken: IMAPError?

    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(_ link: MailLink, longestLiteral: Int = 256 << 20) {
        self.link = link
        self.reader = MailReader(link)
        self.longestLiteral = max(1024, longestLiteral)
    }

    /// True when the server offers this, like `has("IDLE")`.
    public func has(_ capability: String) -> Bool { capabilities.contains(capability.uppercased()) }

    // MARK: - Start and end

    /// Reads the server's hello. Throws when the server says BYE, or is not an IMAP server at all.
    @discardableResult
    public func start() async throws -> IMAPGreeting {
        try await serial {
            if let broken { throw broken }
            guard case .status(let line) = try await next(), line.tag == nil else {
                throw lost(IMAPError(.unreadable, "The mail server did not say hello the IMAP way."))
            }
            note(code: line)
            let greeting: IMAPGreeting
            switch line.kind {
            case .ok: greeting = .ready
            case .preauth: greeting = .signedIn
            case .bye:
                throw lost(IMAPError.from(line, kind: .bye, saying: "The mail server refused the connection"))
            case .no, .bad:
                throw lost(IMAPError.from(line, kind: .unreadable, saying: "The mail server did not say hello the IMAP way"))
            }
            if capabilities.isEmpty { try await askCapabilities() }
            return greeting
        }
    }

    /// Asks the server anew what it can do.
    @discardableResult
    public func refreshCapabilities() async throws -> Set<String> {
        try await serial {
            try await askCapabilities()
            return capabilities
        }
    }

    /// Turns encryption on, for servers on the plain port that offer STARTTLS. Do it before signing in.
    public func startTLS() async throws {
        try await serial {
            guard has("STARTTLS") else {
                throw IMAPError(.notOffered, "This mail server does not offer encryption on this port (no STARTTLS).")
            }
            _ = try await run([.raw("STARTTLS")])
            do { try await link.startTLS() } catch { throw lost(error) }
            // Nothing read before the encryption started may count after it.
            reader.forget()
            capabilities = []
            try await askCapabilities()
        }
    }

    /// Does nothing, but lets the server tell what changed. Read the news with `takeEvents()`.
    public func noop() async throws {
        try await serial { _ = try await run([.raw("NOOP")]) }
    }

    /// Says goodbye and closes the line. Never throws: a line that is already dead is just closed.
    public func logout() async {
        try? await sendDone()
        await enter()
        defer { leave() }
        if broken == nil { _ = try? await run([.raw("LOGOUT")], expectBye: true) }
        markBroken(IMAPError(.closed, "The line to the mail server is closed."))
    }

    /// Drops the line at once, without a goodbye.
    public func close() {
        markBroken(IMAPError(.closed, "The line to the mail server is closed."))
    }

    /// What the server told without being asked since the last call: new mail, removed mail, changed flags, a BYE.
    public func takeEvents() -> [IMAPEvent] {
        let out = events
        events = []
        return out
    }

    // MARK: - One command at a time

    /// Runs the work when no other command is running. Commands never mix on the line.
    func serial<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        await enter()
        defer { leave() }
        return try await work()
    }

    private func enter() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func leave() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    func nextTag() -> String {
        tagNumber += 1
        return "a\(tagNumber)"
    }

    /// True for a tag this client handed out before.
    private func isOldTag(_ tag: String) -> Bool {
        guard tag.hasPrefix("a"), let number = Int(tag.dropFirst()) else { return false }
        return number >= 0 && number <= tagNumber
    }

    // MARK: - Sending and reading

    /// Sends one command and reads up to its end. Untagged data named in `wants` comes back; the rest becomes events.
    /// Throws the server's words on NO and BAD.
    func run(_ args: [IMAPArg], wants: Set<String> = [], expectBye: Bool = false,
             refusedKind: IMAPErrorKind = .no, refusedLead: String = "The mail server said no") async throws -> IMAPOutcome {
        if let broken { throw broken }
        let tag = nextTag()
        var outcome = IMAPOutcome()
        var done: IMAPStatusLine?
        var pending = Data(tag.utf8)

        sending: for arg in args {
            pending.append(0x20)
            var block: Data?
            switch arg {
            case .raw(let text):
                pending.append(contentsOf: text.utf8)
            case .string(let text):
                if let quoted = IMAPText.quoted(text) { pending.append(contentsOf: quoted.utf8) } else { block = Data(text.utf8) }
            case .literal(let data):
                block = data
            }
            guard let block else { continue }
            if has("LITERAL+") || (has("LITERAL-") && block.count <= 4096) {
                // The server takes the block without being asked first.
                pending.append(contentsOf: "{\(block.count)+}\r\n".utf8)
                pending.append(block)
                continue
            }
            pending.append(contentsOf: "{\(block.count)}\r\n".utf8)
            try await write(pending)
            pending = Data()
            while true {
                let response = try await next()
                if case .goAhead = response { break }
                if case .status(let line) = response, line.tag == tag {
                    done = line
                    break sending
                }
                try take(response, wants: wants, expectBye: expectBye, into: &outcome)
            }
            pending.append(block)
        }

        if done == nil {
            pending.append(contentsOf: "\r\n".utf8)
            try await write(pending)
        }
        while done == nil {
            let response = try await next()
            if case .goAhead = response {
                throw lost(IMAPError(.unreadable, "The mail server asked for more when the command was complete."))
            }
            if case .status(let line) = response, line.tag == tag {
                done = line
                break
            }
            try take(response, wants: wants, expectBye: expectBye, into: &outcome)
        }

        guard let done else { throw lost(IMAPError(.unreadable, "The mail server never ended the command.")) }
        return try finish(done, outcome: outcome, refusedKind: refusedKind, refusedLead: refusedLead)
    }

    /// Ends a command: OK gives the outcome, NO and BAD throw with the server's words.
    func finish(_ done: IMAPStatusLine, outcome: IMAPOutcome, refusedKind: IMAPErrorKind = .no,
                refusedLead: String = "The mail server said no", detail: String? = nil) throws -> IMAPOutcome {
        note(code: done)
        var outcome = outcome
        outcome.done = done
        switch done.kind {
        case .ok:
            return outcome
        case .no:
            throw IMAPError.from(done, kind: refusedKind, saying: refusedLead, detail: detail)
        default:
            throw IMAPError.from(done, kind: .bad, saying: "The mail server did not accept the command", detail: detail)
        }
    }

    /// Deals with one answer that is not the end of the running command.
    func take(_ response: IMAPResponse, wants: Set<String>, expectBye: Bool = false, into outcome: inout IMAPOutcome) throws {
        switch response {
        case .goAhead:
            break
        case .status(let line):
            if let tag = line.tag {
                // The answer to a command long gone is skipped. Any other tag was never ours: this is not IMAP.
                if isOldTag(tag) { return }
                throw lost(IMAPError(.unreadable, "This does not look like a mail server's answer: "
                                     + IMAPText.short(Data("\(tag) \(line.kind.rawValue) \(line.text)".utf8), limit: 120)))
            }
            note(code: line)
            if line.kind == .bye, !expectBye {
                add(.bye(line.text))
                throw lost(IMAPError.from(line, kind: .bye, saying: "The mail server hung up"))
            }
            outcome.notes.append(line)
        case .data(let data):
            if data.name == "CAPABILITY", let values = try? data.values() {
                setCapabilities(values.compactMap(\.text))
            }
            if wants.contains(data.name) {
                outcome.data.append(data)
            } else {
                noteEvent(data)
            }
        }
    }

    /// Reads the next whole answer. Empty lines are skipped.
    func next() async throws -> IMAPResponse {
        while true {
            let raw = try await readRaw()
            if raw.literals.isEmpty, raw.texts[0].isEmpty { continue }
            do {
                return try IMAPParser.parse(raw)
            } catch {
                throw lost(error)
            }
        }
    }

    /// Reads one answer off the line: its text, and every counted block inside it.
    private func readRaw() async throws -> IMAPRaw {
        if let broken { throw broken }
        do {
            var line = try await reader.line()
            var texts = [line]
            var literals: [Data] = []
            if IMAPRaw.endsInFreeText(line) { return IMAPRaw(texts: texts) }
            var total = 0
            while let size = IMAPRaw.literalSize(atEndOf: line) {
                total += size
                guard size <= longestLiteral, total <= longestLiteral, literals.count < 10_000 else {
                    throw IMAPError(.tooBig, "The mail server wanted to send more at once than this app will hold.")
                }
                literals.append(try await reader.bytes(size))
                line = try await reader.line()
                texts.append(line)
            }
            return IMAPRaw(texts: texts, literals: literals)
        } catch {
            throw lost(error)
        }
    }

    func write(_ data: Data) async throws {
        if let broken { throw broken }
        do {
            try await link.write(data)
        } catch {
            throw lost(error)
        }
    }

    func write(line: String) async throws {
        try await write(Data((line + "\r\n").utf8))
    }

    // MARK: - When the line breaks

    /// Marks the line as dead and gives back the error to throw. After this, every command fails fast.
    func lost(_ error: Error) -> Error {
        if error is CancellationError {
            markBroken(IMAPError(.closed, "The talk with the mail server was stopped half-way."))
            return error
        }
        let known = (error as? IMAPError)
            ?? IMAPError(.closed, (error as? MailLinkError)?.message ?? error.localizedDescription)
        markBroken(known)
        return known
    }

    private func markBroken(_ error: IMAPError) {
        guard broken == nil else { return }
        broken = IMAPError(.closed, error.kind == .closed ? error.message : "The line to the mail server is closed. " + error.message,
                           serverWords: error.serverWords, code: error.code)
        link.close()
    }

    // MARK: - Capabilities and events

    func askCapabilities() async throws {
        _ = try await run([.raw("CAPABILITY")])
    }

    private func setCapabilities(_ names: [String]) {
        let fresh = Set(names.map { $0.uppercased() })
        guard !fresh.isEmpty else { return }
        capabilities = fresh
        capabilityStamp += 1
    }

    /// Picks up what a status line's bracket code tells everybody: capabilities and alerts.
    func note(code line: IMAPStatusLine) {
        guard let code = line.code else { return }
        if code.name == "CAPABILITY" { setCapabilities(code.values.compactMap(\.text)) }
        if code.name == "ALERT" { add(.alert(line.text)) }
    }

    func add(_ event: IMAPEvent) {
        if idleEvents != nil {
            idleEvents?.append(event)
            return
        }
        events.append(event)
        // Nobody reading the events must not mean they grow for ever.
        if events.count > 5000 { events.removeFirst(events.count - 5000) }
    }

    /// Turns a line nobody asked for into an event, when it is one worth knowing.
    func noteEvent(_ data: IMAPData) {
        let number = data.number.flatMap { UInt32(exactly: $0) }
        switch data.name {
        case "EXISTS":
            if let number { add(.exists(number)) }
        case "RECENT":
            if let number { add(.recent(number)) }
        case "EXPUNGE":
            if let number { add(.expunge(number)) }
        case "FETCH":
            guard let number, let fetched = try? IMAPFetched(data), let flags = fetched["FLAGS"] else { return }
            add(.flags(sequence: number, uid: fetched["UID"]?.uint32, flags: flags.words, modSeq: fetched.modSeq))
        default:
            break
        }
    }
}
