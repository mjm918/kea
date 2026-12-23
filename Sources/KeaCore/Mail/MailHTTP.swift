import Foundation

/// One question to a web server.
public struct MailHTTPRequest: Sendable {
    public var method: String
    /// The path and what follows it, starting with "/".
    public var target: String
    public var headers: [String: String]
    public var body: Data?

    public init(_ method: String, _ target: String, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.target = target
        self.headers = headers
        self.body = body
    }
}

/// A web server's answer.
public struct MailHTTPResponse: Sendable {
    public var status: Int
    /// Header names in small letters. A header that came twice holds both values, with ", " between them.
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// What went wrong with a web answer, in words a person can read.
public struct MailHTTPError: Error, LocalizedError, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Speaks plain HTTP/1.1 over one of Kea's own lines to a mail server.
///
/// JMAP is mail over the web. Kea does not use the Mac's web loader for it, for three reasons: a
/// person's own server may have no encryption at all, or a certificate the Mac does not know (the line
/// asks the person about that one, like for IMAP), and nothing here ever follows a server that says
/// "go ask over there": the answer comes back as it is, and the caller decides.
///
/// One question at a time. The line can be used again while `reusable` is true.
public final class MailHTTPLine: @unchecked Sendable {
    private let link: MailLink
    private let reader: MailReader
    private let hostHeader: String
    private enum Rest { case none, counted(Int), chunked, untilClose }
    private var rest = Rest.none
    /// False once the server said it will close the line, or the line broke.
    public private(set) var reusable = true
    /// True once the first bytes of an answer to the question in hand were read. A question that failed
    /// before that was never heard by a server that had already hung up.
    public private(set) var heard = false
    /// How many answers this line has given.
    public private(set) var answered = 0

    /// The longest head (first line and headers) it will hold.
    static let longestHead = 200

    public init(_ link: MailLink, hostHeader: String) {
        self.link = link
        self.reader = MailReader(link)
        self.reader.longestLine = 64 * 1024
        self.hostHeader = hostHeader
    }

    public func close() {
        reusable = false
        link.close()
    }

    /// Sends a question and reads the whole answer.
    /// - Parameter longest: the most bytes of body it will take.
    public func send(_ request: MailHTTPRequest, longest: Int = 64 << 20) async throws -> MailHTTPResponse {
        var response = try await begin(request)
        if let packed = response.headers["content-encoding"]?.lowercased(), !packed.isEmpty, packed != "identity" {
            close()
            throw MailHTTPError("The server packed its answer (\(packed)) though Kea asked it not to.")
        }
        while let piece = try await piece() {
            response.body.append(piece)
            guard response.body.count <= longest else {
                close()
                throw MailHTTPError("The server's answer is too big.")
            }
        }
        return response
    }

    /// Sends a question and reads the head of the answer. The body then comes from `piece()`, bit by bit.
    public func begin(_ request: MailHTTPRequest) async throws -> MailHTTPResponse {
        heard = false
        guard Self.isToken(request.method), Self.isTarget(request.target) else {
            throw MailHTTPError("That is not an address a web server can be asked for.")
        }
        var head = "\(request.method) \(request.target) HTTP/1.1\r\nHost: \(hostHeader)\r\nUser-Agent: Kea\r\nAccept-Encoding: identity\r\nConnection: keep-alive\r\n"
        for (name, value) in request.headers.sorted(by: { $0.key < $1.key }) {
            guard Self.isToken(name), Self.isValue(value) else { throw MailHTTPError("A header of the question has a character it must not have.") }
            head += "\(name): \(value)\r\n"
        }
        if let body = request.body { head += "Content-Length: \(body.count)\r\n" }
        head += "\r\n"
        var bytes = Data(head.utf8)
        if let body = request.body { bytes.append(body) }
        do {
            try await link.write(bytes)
            let response = try await readHead(method: request.method)
            answered += 1
            return response
        } catch {
            reusable = false
            link.close()
            throw error
        }
    }

    /// The next bytes of the answer's body, or nil when it is all read.
    public func piece() async throws -> Data? {
        do {
            switch rest {
            case .none:
                return nil
            case .counted(let left):
                let take = min(left, 256 * 1024)
                let data = try await reader.bytes(take)
                rest = left - take > 0 ? .counted(left - take) : .none
                return data
            case .chunked:
                let line = String(decoding: try await reader.line(), as: UTF8.self)
                let digits = line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
                guard let size = Int(digits.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0, size <= 64 << 20 else {
                    throw MailHTTPError("The server's answer is broken (a bad chunk).")
                }
                if size == 0 {
                    // What follows the last chunk: more header lines, nearly always none, then an empty line.
                    var lines = 0
                    while !(try await reader.line()).isEmpty {
                        lines += 1
                        guard lines <= Self.longestHead else { throw MailHTTPError("The server's answer is broken (it does not end).") }
                    }
                    rest = .none
                    return nil
                }
                let data = try await reader.bytes(size)
                guard (try await reader.line()).isEmpty else { throw MailHTTPError("The server's answer is broken (a bad chunk).") }
                return data
            case .untilClose:
                // Nobody said how long the answer is: it ends when the server hangs up.
                guard let data = try? await reader.some() else {
                    rest = .none
                    return nil
                }
                return data
            }
        } catch {
            reusable = false
            rest = .none
            link.close()
            throw error
        }
    }

    private func readHead(method: String) async throws -> MailHTTPResponse {
        while true {
            var first = try await reader.line()
            heard = true
            // An empty line before the answer is let through.
            if first.isEmpty { first = try await reader.line() }
            let words = String(decoding: first, as: UTF8.self).split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard words.count >= 2, words[0].hasPrefix("HTTP/1."), let status = Int(words[1]), (100...599).contains(status) else {
                throw MailHTTPError("\(hostHeader) did not answer like a web server.")
            }
            var headers: [String: String] = [:]
            var last: String?
            var lines = 0
            while true {
                let raw = try await reader.line()
                if raw.isEmpty { break }
                lines += 1
                guard lines <= Self.longestHead else { throw MailHTTPError("\(hostHeader) sent too many headers.") }
                let line = String(decoding: raw, as: UTF8.self)
                if let start = line.first, start == " " || start == "\t" {
                    // An old way to carry a long header over two lines.
                    if let last { headers[last] = (headers[last] ?? "") + " " + line.trimmingCharacters(in: .whitespaces) }
                    continue
                }
                guard let colon = line.firstIndex(of: ":") else { continue }
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { continue }
                headers[name] = headers[name].map { $0 + ", " + value } ?? value
                last = name
            }
            // "Go on, I am listening": the real answer follows.
            if (100..<200).contains(status), status != 101 { continue }

            let coding = headers["transfer-encoding"]?.lowercased() ?? ""
            let length = headers["content-length"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if method == "HEAD" || status == 204 || status == 304 {
                rest = .none
            } else if coding.contains("chunked") {
                rest = .chunked
            } else if let length, length >= 0 {
                rest = length == 0 ? .none : .counted(length)
            } else {
                rest = .untilClose
                reusable = false
            }
            if words[0] == "HTTP/1.0" || (headers["connection"]?.lowercased().contains("close") ?? false) { reusable = false }
            return MailHTTPResponse(status: status, headers: headers)
        }
    }

    // MARK: What may go on the line

    private static let tokenMarks = Set("!#$%&'*+-.^_`|~")

    static func isToken(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || tokenMarks.contains(Character($0))) }
    }

    /// A path a question may name: it starts with "/", and has no space, no control character and nothing outside ASCII.
    static func isTarget(_ text: String) -> Bool {
        text.hasPrefix("/") && text.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7F }
    }

    /// A header value that cannot start a second header.
    static func isValue(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F && $0.isASCII }
    }
}
