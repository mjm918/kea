import Foundation

/// One answer from an SMTP server: the three-digit code and every line of words that came with it.
public struct SMTPReply: Sendable, Equatable, CustomStringConvertible {
    /// The three-digit code, such as 250 or 535.
    public var code: Int
    /// The longer code some servers add, such as "5.7.8". Nil when there is none.
    public var enhanced: String?
    /// Each line as the server wrote it, without the three-digit code in front.
    public var lines: [String]

    public init(code: Int, lines: [String]) {
        self.code = code
        self.lines = lines
        self.enhanced = lines.lazy.compactMap { Self.enhancedCode(in: $0, replyCode: code)?.code }.first
    }

    /// The server's words on one line, without the enhanced code.
    public var text: String {
        lines.map { line in
            guard let found = Self.enhancedCode(in: line, replyCode: code) else { return line }
            return found.rest
        }
        .filter { !$0.isEmpty }
        .joined(separator: " ")
    }

    /// Code, enhanced code and words together: what to show a person.
    public var description: String {
        [String(code), enhanced, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// 2xx: the server did what was asked.
    public var isGood: Bool { (200..<300).contains(code) }
    /// 4xx: it did not work now, but trying again later may.
    public var isTemporary: Bool { (400..<500).contains(code) }
    /// 5xx: the server said no, and trying the same thing again will not help.
    public var isPermanent: Bool { (500..<600).contains(code) }

    /// Splits one raw line into its code, whether more lines follow, and its words.
    /// Nil when the line is not an SMTP answer.
    static func split(_ raw: Data) -> (code: Int, more: Bool, text: String)? {
        let bytes = [UInt8](raw)
        guard bytes.count >= 3, bytes[0..<3].allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        let code = bytes[0..<3].reduce(0) { $0 * 10 + Int($1 - 0x30) }
        guard (200..<600).contains(code) else { return nil }
        if bytes.count == 3 { return (code, false, "") }
        guard bytes[3] == 0x2D || bytes[3] == 0x20 else { return nil }
        return (code, bytes[3] == 0x2D, String(decoding: bytes[4...], as: UTF8.self))
    }

    /// Finds an enhanced status code ("5.7.8") at the start of a line. It only counts when its first
    /// digit is the same as the reply code's first digit, as the rules say.
    static func enhancedCode(in line: String, replyCode: Int) -> (code: String, rest: String)? {
        let first = replyCode / 100
        guard first == 2 || first == 4 || first == 5 else { return nil }
        let word = line.prefix { $0 != " " }
        let parts = word.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == String(first),
              parts.allSatisfy({ !$0.isEmpty && $0.count <= 3 && $0.allSatisfy { $0.isASCII && $0.isNumber } })
        else { return nil }
        return (String(word), String(line.dropFirst(word.count).drop { $0 == " " }))
    }
}

/// What an SMTP server said it can do, read from its answer to EHLO.
public struct SMTPCapabilities: Sendable, Equatable {
    /// The name the server gave itself.
    public var serverName = ""
    /// False when the server only understood the old HELO, so it offers no extras.
    public var isExtended = false
    public var startTLS = false
    /// The sign-in ways the server takes, in upper case: "PLAIN", "LOGIN", "XOAUTH2", "OAUTHBEARER", ...
    public var auth: [String] = []
    /// The biggest message the server takes, in bytes. Nil: it did not say. 0: no fixed limit.
    public var size: Int?
    public var eightBitMIME = false
    public var smtpUTF8 = false
    public var pipelining = false
    public var enhancedStatusCodes = false
    /// Every keyword the server listed (upper case), with the words that came after it.
    public var all: [String: String] = [:]

    public init() {}

    /// Reads the lines of a good EHLO answer. The first line is the server's name, the rest are keywords.
    public init(ehlo reply: SMTPReply) {
        isExtended = true
        serverName = reply.lines.first.map { String($0.prefix { $0 != " " }) } ?? ""
        for line in reply.lines.dropFirst() {
            var words = line.split(separator: " ").map(String.init)
            guard var keyword = words.first?.uppercased() else { continue }
            words.removeFirst()
            // Old servers write "AUTH=PLAIN LOGIN" for old clients. It means the same as "AUTH PLAIN LOGIN".
            if keyword.hasPrefix("AUTH="), keyword.count > 5 {
                words.insert(String(keyword.dropFirst(5)), at: 0)
                keyword = "AUTH"
            }
            let rest = words.joined(separator: " ")
            all[keyword] = [all[keyword], rest].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            switch keyword {
            case "STARTTLS": startTLS = true
            case "AUTH":
                for way in words.map({ $0.uppercased() }) where !auth.contains(way) { auth.append(way) }
            case "SIZE": size = words.first.flatMap { Int($0) } ?? 0
            case "8BITMIME": eightBitMIME = true
            case "SMTPUTF8": smtpUTF8 = true
            case "PIPELINING": pipelining = true
            case "ENHANCEDSTATUSCODES": enhancedStatusCodes = true
            default: break
            }
        }
    }

    public func offers(_ way: SMTPSignIn.Way) -> Bool { auth.contains(way.rawValue) }
}

/// What came of handing one message to the server.
public struct SMTPReceipt: Sendable, Equatable {
    /// An address the server would not send to, with its own reason.
    public struct Refusal: Sendable, Equatable {
        public var address: String
        public var reply: SMTPReply

        public init(address: String, reply: SMTPReply) {
            self.address = address
            self.reply = reply
        }
    }

    /// The addresses the server took.
    public var accepted: [String]
    /// The addresses it refused. Only filled when the send was told to go on without them.
    public var refused: [Refusal]
    /// The server's last word after it took the message. It often holds the server's own id for it.
    public var reply: SMTPReply

    public init(accepted: [String], refused: [Refusal], reply: SMTPReply) {
        self.accepted = accepted
        self.refused = refused
        self.reply = reply
    }
}

/// Why sending did not work. `message` is for a person; `reply` keeps the server's own code and words.
public struct SMTPError: Error, LocalizedError, Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// The line broke, timed out, or the server hung up.
        case lineClosed
        /// The server said something that is not SMTP.
        case badReply
        /// The server said no to a step.
        case refused
        /// Encryption was wanted but could not be had. Nothing secret was sent.
        case noEncryption
        /// The server did not take the name and password or token.
        case signInFailed
        /// The server offers no sign-in way that fits what we have.
        case noSignInWay
        /// An address cannot be sent as it is written.
        case badAddress
        /// The server refused one or more of the people the message was for.
        case recipientsRefused
        /// The message is bigger than the server takes.
        case tooBig
        /// A step was asked for at the wrong time, or the line is closed or busy.
        case notReady
    }

    public var kind: Kind
    public var message: String
    public var reply: SMTPReply?
    /// For `recipientsRefused`: who was refused, each with the server's reason.
    public var refused: [SMTPReceipt.Refusal]

    public init(_ kind: Kind, _ message: String, reply: SMTPReply? = nil, refused: [SMTPReceipt.Refusal] = []) {
        self.kind = kind
        self.reply = reply
        self.refused = refused
        if let reply {
            self.message = "\(message) The server said: \(reply)"
        } else if !refused.isEmpty {
            let reasons = refused.map { "\($0.address): \($0.reply)" }.joined(separator: "; ")
            self.message = "\(message) \(reasons)"
        } else {
            self.message = message
        }
    }

    public var errorDescription: String? { message }

    /// True when the server said to try again later (a 4xx answer).
    public var isTemporary: Bool {
        if let reply { return reply.isTemporary }
        return !refused.isEmpty && refused.allSatisfy { $0.reply.isTemporary }
    }
}
