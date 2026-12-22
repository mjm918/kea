import Foundation
import XCTest
@testable import KeaCore

/// A pretend mail server that follows a script: it checks what the client sends and answers what the script says.
final class IMAPScriptedLink: MailLink, @unchecked Sendable {
    enum Step {
        /// Bytes the server sends, handed to the client in one read.
        case server(Data)
        /// Bytes the client must send before the script moves on.
        case client(Data)

        /// A server line (CRLF is added).
        static func s(_ line: String) -> Step { .server(Data((line + "\r\n").utf8)) }
        /// A client line (CRLF is added).
        static func c(_ line: String) -> Step { .client(Data((line + "\r\n").utf8)) }
        /// Server bytes exactly as given.
        static func bytes(_ data: Data) -> Step { .server(data) }
        static func text(_ text: String) -> Step { .server(Data(text.utf8)) }
        /// Client bytes exactly as given.
        static func sends(_ data: Data) -> Step { .client(data) }
    }

    private let lock = NSLock()
    private var steps: [Step]
    private var unmatched = Data()
    private var everything = Data()
    private var problems: [String] = []
    private var isClosed = false
    private var tls = false
    /// How long a read waits for the client to send what the script expects.
    var patience: TimeInterval = 3
    /// When false, the client may only send when the script expects it to: sending early is a mistake.
    var allowsEarlyWrites = true

    init(_ steps: [Step]) { self.steps = steps }

    /// Everything the client wrote, as text.
    var sent: String { lock.withLock { String(decoding: everything, as: UTF8.self) } }
    var closed: Bool { lock.withLock { isClosed } }
    var startedTLS: Bool { lock.withLock { tls } }

    func read() async throws -> Data {
        let deadline = Date().addingTimeInterval(patience)
        while true {
            let ready: Result<Data, MailLinkError>? = lock.withLock {
                if isClosed { return .failure(MailLinkError("The line is closed.")) }
                if let problem = problems.first { return .failure(MailLinkError("Script: \(problem)")) }
                guard let step = steps.first else { return .failure(MailLinkError("The server closed the line.")) }
                guard case .server(let data) = step else { return nil }
                steps.removeFirst()
                match()
                return .success(data)
            }
            if let ready { return try ready.get() }
            if Date() > deadline {
                lock.withLock { problems.append("the client read while the script waited for it to send: \(nextExpected())") }
                throw MailLinkError("Script: the client never sent what was expected.")
            }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    func write(_ data: Data) async throws {
        try lock.withLock {
            if isClosed { throw MailLinkError("The line is closed.") }
            everything.append(data)
            unmatched.append(data)
            match()
            if !allowsEarlyWrites, !unmatched.isEmpty, problems.isEmpty, case .server? = steps.first {
                problems.append("the client sent \(show(unmatched)) before reading what the server said")
            }
        }
    }

    func startTLS() async throws { lock.withLock { tls = true } }

    func close() { lock.withLock { isClosed = true } }

    /// Lines up what the client wrote with the client steps at the head of the script. Call with the lock held.
    private func match() {
        while !unmatched.isEmpty, case .client(let expected)? = steps.first {
            if unmatched.count >= expected.count {
                guard unmatched.prefix(expected.count) == expected else {
                    problems.append("expected \(show(expected)) but the client sent \(show(unmatched))")
                    return
                }
                unmatched = Data(unmatched.dropFirst(expected.count))
                steps.removeFirst()
            } else {
                if expected.prefix(unmatched.count) != unmatched {
                    problems.append("expected \(show(expected)) but the client sent \(show(unmatched))")
                }
                return
            }
        }
    }

    private func nextExpected() -> String {
        if case .client(let expected)? = steps.first { return show(expected) }
        return "nothing"
    }

    private func show(_ data: Data) -> String {
        String(decoding: data.prefix(300), as: UTF8.self)
            .replacingOccurrences(of: "\r", with: "\\r").replacingOccurrences(of: "\n", with: "\\n")
    }

    /// Fails the test when the client sent something off-script, or the script was not played to its end.
    func verify(file: StaticString = #filePath, line: UInt = #line) {
        let (problems, left, unmatched) = lock.withLock { (self.problems, self.steps.count, self.unmatched) }
        for problem in problems { XCTFail("Script: \(problem)", file: file, line: line) }
        XCTAssertEqual(left, 0, "steps of the script were never reached", file: file, line: line)
        XCTAssertEqual(show(unmatched), "", "the client sent more than the script expected", file: file, line: line)
    }
}

/// Shared helpers for the client tests.
class IMAPClientTestCase: XCTestCase {
    typealias Step = IMAPScriptedLink.Step

    /// A client that has read a hello with these capabilities, followed by the rest of the script.
    func started(_ capabilities: String = "IMAP4rev1", _ steps: [Step]) async throws -> (IMAPClient, IMAPScriptedLink) {
        let link = IMAPScriptedLink([.s("* OK [CAPABILITY \(capabilities)] ready")] + steps)
        let client = IMAPClient(link)
        try await client.start()
        return (client, link)
    }

    /// Runs the work and hands back the IMAP error it must throw.
    func failure<T>(_ work: () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async -> IMAPError? {
        do {
            _ = try await work()
            XCTFail("nothing was thrown", file: file, line: line)
            return nil
        } catch let error as IMAPError {
            return error
        } catch {
            XCTFail("not an IMAPError: \(error)", file: file, line: line)
            return nil
        }
    }
}
