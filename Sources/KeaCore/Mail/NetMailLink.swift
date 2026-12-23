import Foundation

/// How a line to a mail server is kept private. The same thing as an account's `MailWire`.
public typealias NetSecurity = MailWire

/// A real line to a mail server, made with Foundation's stream task.
///
/// The system checks the server's certificate and its name. Nothing here turns that off, except the
/// test switch, which only works for a server on this same Mac.
///
/// Reading and writing may happen from two tasks at once (IMAP IDLE needs that), but only one reader
/// and one writer at a time.
///
/// Time limits are kept by this class, not by the system: the system's own read timeout does not
/// run while an encryption handshake is stuck, and it can call back twice. A read or write that runs
/// out of time ends the line, because the system may still be holding bytes for it.
public final class NetMailLink: MailLink, @unchecked Sendable {
    public let host: String
    public let port: Int
    public let security: NetSecurity

    private let session: URLSession
    private let task: URLSessionStreamTask
    private let gate: NetMailLinkGate
    private let writeLimit: TimeInterval
    private let lock = NSLock()
    private var early = Data()
    private var closed = false
    private var ended = false
    private var timedOut = false
    /// The reads and writes that are waiting right now, so closing the line can let them go at once.
    private var waiting: [UUID: @Sendable (MailLinkError) -> Void] = [:]
    private var encrypted: Bool
    private var readLimit: TimeInterval

    /// The most bytes one read hands back.
    private static let chunk = 64 * 1024

    /// True for the names that mean "this Mac": 127.0.0.1, ::1 and localhost.
    public static func isLoopback(_ host: String) -> Bool {
        ["127.0.0.1", "::1", "localhost"].contains(bare(host))
    }

    /// Opens a line and waits for the server's first bytes. Mail servers always speak first, so this
    /// is how we know the line is really up (and, for `.tls`, that the certificate was accepted).
    /// Those first bytes are kept and come out of the first `read()`.
    ///
    /// - Parameters:
    ///   - security: `.plain` is refused for any host that is not this Mac.
    ///   - connectTimeout: how long to wait for the line and the server's first bytes.
    ///   - readTimeout: how long each later `read()` waits. Change it later with `readTimeout`.
    ///   - acceptAnyCertificateForTests: for tests only. Takes any certificate, and only when the
    ///     host is this Mac; for any other host the call is refused.
    ///   - speaksFirst: false for a web server (JMAP), which waits for the client to ask. Then nothing is
    ///     waited for here, and a server that is not there shows up as an error from the first write or read.
    public static func open(
        host: String, port: Int, security: NetSecurity,
        connectTimeout: TimeInterval = 30, readTimeout: TimeInterval = 60, writeTimeout: TimeInterval = 60,
        acceptAnyCertificateForTests: Bool = false, speaksFirst: Bool = true
    ) async throws -> NetMailLink {
        let name = bare(host)
        guard !name.isEmpty, name.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F }) else {
            throw MailLinkError("\"\(host)\" is not a server name.")
        }
        guard (1...65535).contains(port) else { throw MailLinkError("\(port) is not a port number.") }
        let local = isLoopback(name)
        if security == .plain, !local {
            throw MailLinkError("A line without encryption is only allowed to this Mac itself, not to \(name).")
        }
        if acceptAnyCertificateForTests, !local {
            throw MailLinkError("Certificates can only be left unchecked for a test server on this Mac, not for \(name).")
        }

        let config = URLSessionConfiguration.ephemeral
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = false
        config.urlCache = nil
        let gate = NetMailLinkGate(acceptAny: acceptAnyCertificateForTests && local, host: name, port: port)
        let session = URLSession(configuration: config, delegate: gate, delegateQueue: nil)
        let task = session.streamTask(withHostName: name, port: port)
        if security == .tls { task.startSecureConnection() }
        let link = NetMailLink(host: name, port: port, security: security, session: session, task: task, gate: gate,
                               readLimit: readTimeout, writeLimit: writeTimeout)
        task.resume()
        guard speaksFirst else { return link }
        do {
            let first = try await link.pull(timeout: connectTimeout)
            link.lock.withLock { link.early = first }
        } catch {
            link.close()
            throw error
        }
        return link
    }

    private init(host: String, port: Int, security: NetSecurity, session: URLSession, task: URLSessionStreamTask,
                 gate: NetMailLinkGate, readLimit: TimeInterval, writeLimit: TimeInterval) {
        self.gate = gate
        self.host = host
        self.port = port
        self.security = security
        self.session = session
        self.task = task
        self.readLimit = readLimit
        self.writeLimit = writeLimit
        self.encrypted = security == .tls
    }

    deinit { close() }

    /// How long a `read()` waits for the server. Make it long before IMAP IDLE; 0 waits for ever.
    /// A read that runs out of time ends the line: open a new one after that.
    public var readTimeout: TimeInterval {
        get { lock.withLock { readLimit } }
        set { lock.withLock { readLimit = newValue } }
    }

    /// True once everything on the line is encrypted.
    public var isEncrypted: Bool { lock.withLock { encrypted } }

    public func read() async throws -> Data {
        let (kept, limit) = lock.withLock { () -> (Data, TimeInterval) in
            let kept = early
            early = Data()
            return (kept, readLimit)
        }
        if !kept.isEmpty { return kept }
        return try await pull(timeout: limit)
    }

    public func write(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        try check()
        let task = self.task
        do {
            try await timed(writeLimit) { (wait: NetMailLinkWait<Void>) in
                task.write(data, timeout: 0) { error in
                    wait.finish(error.map { .failure($0) } ?? .success(()))
                }
            }
        } catch {
            throw explain(error)
        }
    }

    /// Asks the system to start encryption now. The handshake runs before the next read or write, so
    /// a certificate that cannot be trusted shows up as an error from that next call.
    public func startTLS() async throws {
        try check()
        let already = lock.withLock { () -> Bool in
            if encrypted { return true }
            encrypted = true
            early = Data()   // bytes that came in the open must never be read as part of the private talk
            return false
        }
        guard !already else { throw MailLinkError("The line to \(host) is already encrypted.") }
        task.startSecureConnection()
    }

    public func close() { end(timedOut: false) }

    // MARK: - Inside

    private func check() throws {
        if let gone = lock.withLock({ closed ? closedError() : nil }) { throw gone }
    }

    /// What to say about a line that is closed. Call it with the lock held.
    private func closedError() -> MailLinkError {
        timedOut ? MailLinkError("\(host) (port \(port)) did not answer in time.") : MailLinkError("The line to \(host) is closed.")
    }

    /// One read from the system. Closing the link, or cancelling the task that waits, ends it.
    private func pull(timeout: TimeInterval) async throws -> Data {
        try check()
        if lock.withLock({ ended }) { throw MailLinkError("\(host) closed the line.") }
        let task = self.task
        do {
            let (data, atEnd) = try await timed(timeout) { (wait: NetMailLinkWait<(Data?, Bool)>) in
                task.readData(ofMinLength: 1, maxLength: Self.chunk, timeout: 0) { data, atEnd, error in
                    wait.finish(error.map { .failure($0) } ?? .success((data, atEnd)))
                }
            }
            if atEnd { lock.withLock { ended = true } }
            if let data, !data.isEmpty { return data }
            try check()   // an empty read after our own close() is us hanging up, not the server
            throw MailLinkError("\(host) closed the line.")
        } catch let error as MailLinkError {
            throw error
        } catch {
            throw explain(error)
        }
    }

    /// Runs one system call that answers through `wait`, with our own clock beside it. When the clock
    /// runs out, or the waiting task is cancelled, the line is ended and the call comes back with an
    /// error. Whatever the system says after that is ignored.
    private func timed<T>(_ seconds: TimeInterval, _ start: (NetMailLinkWait<T>) -> Void) async throws -> T {
        let wait = NetMailLinkWait<T>()
        let late = MailLinkError("\(host) (port \(port)) did not answer in time.")
        let gone = MailLinkError("The line to \(host) is closed.")
        let clock = DispatchWorkItem { [weak self] in
            guard wait.finish(.failure(late)) else { return }
            self?.end(timedOut: true)
        }
        let ticket = UUID()
        lock.withLock { waiting[ticket] = { wait.finish(.failure($0)) } }
        defer {
            clock.cancel()
            lock.withLock { waiting[ticket] = nil }
        }
        try check()   // the line may have been closed between the caller's check and the ticket
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                guard wait.begin(continuation) else { return }   // cancelled before it began
                if seconds > 0 { DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: clock) }
                start(wait)
            }
        } onCancel: {
            if wait.finish(.failure(gone)) { self.end(timedOut: false) }
        }
    }

    /// Ends the line for good. Returns false when it was already ended.
    @discardableResult
    private func end(timedOut late: Bool) -> Bool {
        let stopped = lock.withLock { () -> (error: MailLinkError, waiting: [@Sendable (MailLinkError) -> Void])? in
            if closed { return nil }
            closed = true
            timedOut = late
            early = Data()
            let all = Array(waiting.values)
            waiting = [:]
            return (closedError(), all)
        }
        guard let stopped else { return false }
        task.cancel()
        session.invalidateAndCancel()
        // Do not count on the system to answer the calls it still holds: let their tasks go now.
        for letGo in stopped.waiting { letGo(stopped.error) }
        return true
    }

    /// Turns a system error into words a person can read.
    private func explain(_ error: Error) -> MailLinkError {
        if let known = error as? MailLinkError { return known }
        // The certificate was shown and refused: say so, before anything else that followed from it.
        if let shown = gate.refused {
            return MailLinkError(shown.changed
                ? "The certificate of \(host) is not the one you chose to trust, so nothing was sent."
                : "The certificate of \(host) is not one this Mac knows, so nothing was sent.")
        }
        if let gone = lock.withLock({ closed ? closedError() : nil }) { return gone }
        let ns = error as NSError
        let place = "\(host) (port \(port))"
        // Trouble with encryption comes as a bare system number in the -9800s (the Secure Transport list).
        if ns.domain == NSOSStatusErrorDomain, (-9899 ... -9800).contains(ns.code) {
            switch ns.code {
            case -9843:
                return MailLinkError("The certificate of \(host) is for another server name, so nothing was sent.")
            case -9814, -9815:
                return MailLinkError("The certificate of \(host) is out of date, so nothing was sent.")
            case -9807, -9808, -9812, -9813, -9825, -9841, -9842:
                return MailLinkError("The certificate of \(host) could not be trusted, so nothing was sent.")
            case -9805, -9806, -9816:
                return MailLinkError("\(host) closed the line while encryption was being set up.")
            default:
                return MailLinkError("Could not set up encryption with \(place) (system error \(ns.code)).")
            }
        }
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut:
                return MailLinkError("\(place) did not answer in time.")
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                return MailLinkError("No server was found with the name \(host).")
            case NSURLErrorCannotConnectToHost:
                return MailLinkError("Could not connect to \(place).")
            case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
                return MailLinkError("This Mac is not connected to the internet.")
            case NSURLErrorNetworkConnectionLost:
                return MailLinkError("The line to \(host) was lost.")
            case NSURLErrorCancelled:
                return MailLinkError("The line to \(host) is closed.")
            case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
                 NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired:
                return MailLinkError("The certificate of \(host) could not be trusted, so nothing was sent.")
            case NSURLErrorSecureConnectionFailed:
                return MailLinkError("Could not set up encryption with \(place).")
            default:
                break
            }
        }
        if ns.domain == NSPOSIXErrorDomain {
            switch Int32(ns.code) {
            case ECONNREFUSED: return MailLinkError("Could not connect to \(place).")
            case ECONNRESET, EPIPE, ENOTCONN: return MailLinkError("The line to \(host) was lost.")
            case ETIMEDOUT: return MailLinkError("\(place) did not answer in time.")
            default: break
            }
        }
        return MailLinkError("The line to \(place) failed: \(ns.localizedDescription)")
    }

    /// The host without the square brackets some people put around an IPv6 address, in lower case.
    private static func bare(_ host: String) -> String {
        var name = host.trimmingCharacters(in: .whitespaces).lowercased()
        if name.hasPrefix("["), name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
        return name
    }
}

/// Answers the system's certificate question for a `NetMailLink`. The Mac's own check decides, with two
/// exceptions: a certificate the person chose to trust for exactly this server (see `MailTrust`), and the
/// test switch, which the link only hands over for a server on this Mac.
final class NetMailLinkGate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let acceptAny: Bool
    private let host: String
    private let port: Int
    private let lock = NSLock()
    private var shown: MailCertificate?

    /// The certificate this line was stopped for, if it was.
    var refused: MailCertificate? { lock.withLock { shown } }

    init(acceptAny: Bool, host: String, port: Int) {
        self.acceptAny = acceptAny
        self.host = host
        self.port = port
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        answer(challenge, completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        answer(challenge, completionHandler)
    }

    private func answer(_ challenge: URLAuthenticationChallenge,
                        _ done: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust else {
            done(.performDefaultHandling, nil)
            return
        }
        if acceptAny, NetMailLink.isLoopback(space.host) {
            done(.useCredential, URLCredential(trust: trust))
            return
        }
        let verdict = MailTrust.judge(trust, host: host, port: port)
        if verdict.pass {
            // A pinned certificate is taken as it is. Anything else goes the Mac's usual way.
            if verdict.pinned { done(.useCredential, URLCredential(trust: trust)) } else { done(.performDefaultHandling, nil) }
            return
        }
        if let certificate = verdict.shown {
            lock.withLock { shown = certificate }
            MailTrust.shared.noteRefused(certificate)
        }
        done(.cancelAuthenticationChallenge, nil)
    }
}

/// Holds the task that waits for one system call, and lets it go exactly once. The system has been
/// seen to answer one read twice; the second answer must be dropped, not crash the app.
private final class NetMailLinkWait<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var early: Result<T, Error>?
    private var done = false

    /// Takes the waiting task. False when the answer was already in, in which case the task is let go now.
    func begin(_ continuation: CheckedContinuation<T, Error>) -> Bool {
        let early = lock.withLock { () -> Result<T, Error>? in
            if let early = self.early { return early }
            self.continuation = continuation
            return nil
        }
        guard let early else { return true }
        continuation.resume(with: early)
        return false
    }

    /// Lets the waiting task go with this answer. True only for the first caller.
    @discardableResult
    func finish(_ result: Result<T, Error>) -> Bool {
        let waiting = lock.withLock { () -> (Bool, CheckedContinuation<T, Error>?) in
            if done { return (false, nil) }
            done = true
            if let continuation {
                self.continuation = nil
                return (true, continuation)
            }
            early = result
            return (true, nil)
        }
        waiting.1?.resume(with: result)
        return waiting.0
    }
}
