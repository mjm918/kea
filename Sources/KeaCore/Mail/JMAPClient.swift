import Foundation

/// Where a JMAP server is, the way a person types it: "https://mail.example.com",
/// "http://192.168.1.5:8080/jmap/session", or just "mail.example.com".
public struct JMAPAddress: Equatable, Sendable {
    /// `.tls` for https. For http: `.open`, or `.plain` when the server is this Mac itself.
    public var wire: MailWire
    public var host: String
    public var port: Int
    /// The path of the server's session, or "" to ask at the usual place.
    public var path: String

    public init(wire: MailWire, host: String, port: Int, path: String = "") {
        self.wire = wire
        self.host = host
        self.port = port
        self.path = path
    }

    /// The place every JMAP server is asked first, when no path was typed.
    public static let usualPath = "/.well-known/jmap"

    public var isEncrypted: Bool { wire == .tls }

    /// Reads what a person typed. No scheme means https. Nil when it is not a web address of a server.
    public static func parse(_ typed: String) -> JMAPAddress? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              // A name or password inside the address would end up in logs and settings: they have fields of their own.
              parts.user == nil, parts.password == nil else { return nil }
        var host = (parts.encodedHost ?? parts.host ?? "").lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty, host.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F && $0 != "/" && $0 != "@" }) else { return nil }
        let secure = scheme == "https"
        let port = parts.port ?? (secure ? 443 : 80)
        guard (1...65535).contains(port) else { return nil }
        var path = parts.percentEncodedPath
        if let query = parts.percentEncodedQuery, !query.isEmpty { path += "?" + query }
        if path == "/" { path = "" }
        guard path.isEmpty || MailHTTPLine.isTarget(path) else { return nil }
        return JMAPAddress(wire: secure ? .tls : (NetMailLink.isLoopback(host) ? .plain : .open), host: host, port: port, path: path)
    }

    private var bracketed: String { host.contains(":") ? "[\(host)]" : host }
    private var usualPort: Int { isEncrypted ? 443 : 80 }

    /// The server's name as a web question carries it.
    public var hostHeader: String { port == usualPort ? bracketed : "\(bracketed):\(port)" }

    /// "https://mail.example.com", with the port only when it is not the usual one.
    public var origin: String { (isEncrypted ? "https://" : "http://") + hostHeader }

    /// The whole address, as it would be typed.
    public var text: String { origin + path }

    /// Where on this server a web address the server named points.
    /// - Returns: the path there, and false when the address names another server (or another port, or leaves
    ///   encryption). Nil when it is not a web address at all.
    public func place(of named: String) -> (path: String, here: Bool, origin: String)? {
        let text = named.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("/"), !text.hasPrefix("//") { return MailHTTPLine.isTarget(text) ? (text, true, origin) : nil }
        guard let cut = text.range(of: "://") else { return nil }
        let scheme = text[..<cut.lowerBound].lowercased()
        guard scheme == "http" || scheme == "https" else { return nil }
        let after = text[cut.upperBound...]
        let end = after.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? after.endIndex
        let authority = after[..<end].lowercased()
        var path = String(after[end...])
        if let hash = path.firstIndex(of: "#") { path = String(path[..<hash]) }
        if !path.hasPrefix("/") { path = "/" + path }
        guard !authority.isEmpty, !authority.contains("@"), MailHTTPLine.isTarget(path) else { return nil }
        var name = authority
        var port = scheme == "https" ? 443 : 80
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            name = String(authority[authority.index(after: authority.startIndex)..<close])
            let tail = authority[authority.index(after: close)...]
            if tail.hasPrefix(":") { port = Int(tail.dropFirst()) ?? -1 } else if !tail.isEmpty { return nil }
        } else if let colon = authority.lastIndex(of: ":") {
            name = String(authority[..<colon])
            port = Int(authority[authority.index(after: colon)...]) ?? -1
        }
        let here = name == host && port == self.port && (scheme == "https") == isEncrypted
        return (path, here, scheme + "://" + authority)
    }
}

/// What went wrong with a JMAP server, in words a person can read.
public struct JMAPError: Error, LocalizedError, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The server did not take the name and the password or token.
        case signIn
        /// A web server answered, but not as a JMAP server.
        case notJMAP
        /// The server sent Kea on to another server. Kea does not carry the password there.
        case elsewhere
        /// The server had trouble of its own, or said no to the whole question.
        case server
        /// The server said no to one call. `type` holds its own name for why.
        case method
    }

    public var kind: Kind
    public var message: String
    /// The server's own name for what went wrong in one call: "cannotCalculateChanges", "notFound"…
    public var type: String

    public init(_ kind: Kind, _ message: String, type: String = "") {
        self.kind = kind
        self.message = message
        self.type = type
    }

    public var errorDescription: String? { message }
}

/// What a JMAP server said about itself and the account when Kea signed in.
public struct JMAPSessionInfo: Equatable, Sendable {
    /// Where questions go.
    public var apiPath = ""
    /// Where a mail's source is fetched, with {accountId}, {blobId}, {name} and {type} still to fill in.
    public var downloadPath = ""
    /// Where a new mail's source is handed over, with {accountId} still to fill in.
    public var uploadPath = ""
    /// Where the server tells of changes as they happen. Empty when it does not.
    public var eventPath = ""
    /// The account whose mail this is.
    public var account = ""
    /// The account mail is sent from. Empty when this server does not send mail.
    public var sendAccount = ""
    public var username = ""
    /// Changes when anything above may have changed.
    public var state = ""
    public var mostInGet = 500
    public var mostInSet = 500
    public var mostUpload = 50_000_000
    /// Another server the session named for its work, when it did. Kea still asks only the typed one.
    public var namedElsewhere = ""

    public var canSend: Bool { !sendAccount.isEmpty }
}

/// Talks to one JMAP server: finds its session, asks its questions, and moves whole mails in and out.
///
/// Two rules about the password or token, which no setting changes:
/// - It only ever goes to the server the person typed: same name, same port, and never from https down to http.
///   A server that says "ask over there" is not followed, and web addresses in the session that name another
///   server are asked on the typed server in their place.
/// - It is never written into an address, only into the sign-in header.
public actor JMAPClient {
    /// What a line to the server is for. It decides how long a silent line is waited on.
    public enum LinkUse: Sendable {
        case work
        /// Waits for the server's word that something changed: silent for a while at a time.
        case watch
        /// Only asks whether a server is there. It gives up fast.
        case probe
    }

    public typealias LinkMaker = @Sendable (_ address: JMAPAddress, _ use: LinkUse) async throws -> MailLink

    public static let core = "urn:ietf:params:jmap:core"
    public static let mail = "urn:ietf:params:jmap:mail"
    public static let submission = "urn:ietf:params:jmap:submission"
    /// The kind of answer asked for. Apache James speaks an older draft unless the standard is named; other servers skip the extra word.
    static let json = "application/json; jmapVersion=rfc-8621"

    public nonisolated let address: JMAPAddress
    private let user: String
    private let secret: String
    private let token: Bool
    private let link: LinkMaker
    private let use: LinkUse

    private var line: MailHTTPLine?
    private var watchLine: MailHTTPLine?
    private var info: JMAPSessionInfo?
    private var stale = false
    private var tail: Task<Void, Never>?

    /// - Parameters:
    ///   - secret: the password, or the token when `token` is true.
    ///   - use: `.probe` for a client that only tries a server before the account is saved.
    public init(address: JMAPAddress, user: String, secret: String, token: Bool, link: @escaping LinkMaker, use: LinkUse = .work) {
        self.address = address
        self.user = user
        self.secret = secret
        self.token = token
        self.link = link
        self.use = use
    }

    /// Hangs up every line. The client can still be used after: it opens new ones.
    public func close() {
        line?.close()
        line = nil
        watchLine?.close()
        watchLine = nil
    }

    // MARK: One thing at a time

    /// Questions on the work line go one after the other: an answer must be read whole before the next question.
    private func inOrder<T: Sendable>(_ job: @escaping @Sendable () async throws -> T) async throws -> T {
        let before = tail
        let task = Task { () async throws -> T in
            await before?.value
            return try await job()
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    // MARK: The sign-in header

    private nonisolated func key() throws -> String {
        if token {
            guard !secret.isEmpty else { throw JMAPError(.signIn, "No token is saved for this account.") }
            guard MailHTTPLine.isValue(secret), !secret.contains(" ") else { throw JMAPError(.signIn, "The token has a character a token cannot have.") }
            return "Bearer " + secret
        }
        guard !secret.isEmpty else { throw JMAPError(.signIn, "No password is saved for this account.") }
        return "Basic " + Data("\(user):\(secret)".utf8).base64EncodedString()
    }

    // MARK: Asking

    private func dropLine() {
        line?.close()
        line = nil
    }

    /// One question and its answer on the work line.
    /// - Parameters:
    ///   - repeatable: asking twice does no harm. Then a question that a line which sat idle never carried is asked again.
    ///   - fresh: use a new line, so the question is not lost on one the server has already hung up.
    private func roundTrip(_ request: MailHTTPRequest, repeatable: Bool = true, fresh: Bool = false, longest: Int = 64 << 20) async throws -> MailHTTPResponse {
        if fresh { dropLine() }
        if let old = line, old.reusable {
            do {
                let response = try await old.send(request, longest: longest)
                if !old.reusable { dropLine() }
                return response
            } catch {
                let heard = old.heard
                dropLine()
                guard repeatable, !heard, !(error is MailHTTPError) else { throw error }
            }
        }
        let made = MailHTTPLine(try await link(address, use), hostHeader: address.hostHeader)
        line = made
        do {
            let response = try await made.send(request, longest: longest)
            if !made.reusable { dropLine() }
            return response
        } catch {
            dropLine()
            throw error
        }
    }

    /// The server's no to a whole question, in words.
    /// - Parameter atTheDoor: the question was the sign-in itself. Only there does "not allowed" mean the sign-in is no good;
    ///   later it means the server will not do this one thing (a full quota, say), and asking for the password again would not help.
    private nonisolated func refusal(_ response: MailHTTPResponse, doing: String, atTheDoor: Bool = false) -> JMAPError {
        let said = (try? JSONValue.parse(response.body)).flatMap { $0["detail"]?.stringValue ?? $0["title"]?.stringValue } ?? ""
        let more = said.isEmpty ? "" : " It says: \(String(said.prefix(300)))"
        switch response.status {
        case 401:
            return JMAPError(.signIn, token ? "\(address.host) did not take the token." : "\(address.host) did not take the user name and password.")
        case 403:
            return JMAPError(atTheDoor ? .signIn : .server, "\(address.host) does not let this sign-in \(doing).\(more)")
        case 300..<400:
            let to = response.headers["location"].flatMap { address.place(of: $0) }
            let where_ = to.map { $0.here ? address.origin + $0.path : $0.origin } ?? "another address"
            return JMAPError(.elsewhere, "\(address.host) sent Kea on to \(where_). Kea does not follow that with your password.")
        case 404:
            return JMAPError(.notJMAP, "\(address.host) has nothing at the address it gave to \(doing).")
        case 429:
            return JMAPError(.server, "\(address.host) says Kea asks too often. Kea tries again later.")
        default:
            return JMAPError(.server, "\(address.host) could not \(doing) (error \(response.status)).\(more)")
        }
    }

    // MARK: The session

    /// What the server said about itself. Asked once, and again when the server says it changed.
    public func session(fresh: Bool = false) async throws -> JMAPSessionInfo {
        if let info, !fresh, !stale { return info }
        return try await inOrder { try await self.sessionNow(fresh: fresh) }
    }

    private func sessionNow(fresh: Bool = false) async throws -> JMAPSessionInfo {
        if let info, !fresh, !stale { return info }
        let key = try key()
        // With no path typed, the usual place is asked first, then the two places servers keep it when the usual one is not set up.
        var places = address.path.isEmpty ? [JMAPAddress.usualPath, "/jmap/session", "/jmap/"] : [address.path]
        var target = places.removeFirst()
        var hops = 0
        while true {
            let response = try await roundTrip(MailHTTPRequest("GET", target, headers: ["Accept": Self.json, "Authorization": key]), longest: 4 << 20)
            if response.status == 404 || response.status == 405, !places.isEmpty {
                target = places.removeFirst()
                continue
            }
            if [301, 302, 303, 307, 308].contains(response.status) {
                // The usual place often only points at the real one. That is followed on this same server, and nowhere else.
                guard let location = response.headers["location"], let next = address.place(of: location) else {
                    throw JMAPError(.notJMAP, "\(address.host) sent Kea on, but did not say where to.")
                }
                guard next.here else {
                    throw JMAPError(.elsewhere, "\(address.host) says its mail is at \(next.origin). Kea does not carry your password to another server by itself. If that is your server, type \(next.origin + next.path) as the server address.")
                }
                hops += 1
                guard hops <= 5 else { throw JMAPError(.notJMAP, "\(address.host) keeps sending Kea in circles.") }
                target = next.path
                continue
            }
            guard response.status == 200 else {
                if response.status == 404 {
                    throw JMAPError(.notJMAP, address.path.isEmpty
                        ? "No JMAP was found at \(address.origin). If your server has it at another path, type the whole address."
                        : "No JMAP was found at \(address.text).")
                }
                throw refusal(response, doing: "sign in", atTheDoor: true)
            }
            guard let said = try? JSONValue.parse(response.body), let found = Self.read(said, at: address) else {
                throw JMAPError(.notJMAP, "\(address.host) answered, but not as a JMAP mail server.")
            }
            info = found
            stale = false
            return found
        }
    }

    /// Reads a session. Nil when it is not one, or holds no mail.
    static func read(_ said: JSONValue, at address: JMAPAddress) -> JMAPSessionInfo? {
        guard let api = said["apiUrl"]?.stringValue, let apiPlace = address.place(of: api), let accounts = said["accounts"]?.objectValue else { return nil }
        var info = JMAPSessionInfo()
        info.apiPath = apiPlace.path
        if !apiPlace.here { info.namedElsewhere = apiPlace.origin }
        for (name, keyPath) in [("downloadUrl", \JMAPSessionInfo.downloadPath), ("uploadUrl", \JMAPSessionInfo.uploadPath), ("eventSourceUrl", \JMAPSessionInfo.eventPath)] {
            guard let text = said[name]?.stringValue, let place = address.place(of: text) else { continue }
            info[keyPath: keyPath] = place.path
            if !place.here, info.namedElsewhere.isEmpty { info.namedElsewhere = place.origin }
        }
        let primary = said["primaryAccounts"]?.objectValue ?? [:]
        func holds(_ account: String, _ what: String) -> Bool { accounts[account]?["accountCapabilities"]?[what] != nil }
        info.account = primary[mail]?.stringValue ?? accounts.keys.sorted().first { holds($0, mail) } ?? ""
        guard !info.account.isEmpty, accounts[info.account] != nil else { return nil }
        if said["capabilities"]?[submission] != nil {
            let sender = primary[submission]?.stringValue ?? info.account
            if holds(sender, submission) { info.sendAccount = sender }
        }
        info.username = said["username"]?.stringValue ?? ""
        info.state = said["state"]?.stringValue ?? ""
        let limits = said["capabilities"]?[core]
        // A server may ask for less than Kea's own limits, never for more.
        if let most = limits?["maxObjectsInGet"]?.intValue, most > 0 { info.mostInGet = min(most, info.mostInGet) }
        if let most = limits?["maxObjectsInSet"]?.intValue, most > 0 { info.mostInSet = min(most, info.mostInSet) }
        if let most = limits?["maxSizeUpload"]?.intValue, most > 0 { info.mostUpload = min(most, 200_000_000) }
        return info
    }

    // MARK: Calls

    /// Asks the server's methods, in order, in one question.
    /// - Returns: one answer for each call the server answered, in order.
    public func call(_ calls: [(name: String, args: JSONValue)], sending: Bool = false, repeatable: Bool = true) async throws -> [(name: String, args: JSONValue)] {
        try await inOrder { try await self.callNow(calls, sending: sending, repeatable: repeatable) }
    }

    /// One call. The server's no to it is thrown.
    public func ask(_ name: String, _ args: JSONValue, sending: Bool = false) async throws -> JSONValue {
        guard let answer = try await call([(name, args)], sending: sending).first else {
            throw JMAPError(.server, "\(address.host) gave no answer to \(name).")
        }
        if answer.name == "error" { throw Self.refused(name, answer.args) }
        return answer.args
    }

    /// The server's no to one call, in words.
    public static func refused(_ name: String, _ args: JSONValue) -> JMAPError {
        let type = args["type"]?.stringValue ?? "unknown"
        let said = args["description"]?.stringValue ?? ""
        let words: String
        switch type {
        case "unknownMethod": words = "The server does not know \"\(name)\". It may be too old for this."
        case "accountReadOnly": words = "The server lets this account only read mail."
        case "forbidden": words = "The server does not let this account do that."
        case "overQuota": words = "The mailbox is full."
        case "requestTooLarge", "tooLarge": words = "That is more than the server takes at once."
        case "serverUnavailable", "serverFail", "serverPartialFail": words = "The mail server has trouble of its own right now."
        default: words = "The server said no to \(name) (\(type))."
        }
        return JMAPError(.method, said.isEmpty ? words : words + " It says: " + String(said.prefix(300)), type: type)
    }

    private func callNow(_ calls: [(name: String, args: JSONValue)], sending: Bool, repeatable: Bool) async throws -> [(name: String, args: JSONValue)] {
        let info = try await sessionNow()
        let question: JSONValue = [
            "using": .array(([Self.core, Self.mail] + (sending ? [Self.submission] : [])).map { .string($0) }),
            "methodCalls": .array(calls.enumerated().map { .array([.string($1.name), $1.args, .string(String($0))]) }),
        ]
        let headers = ["Accept": Self.json, "Content-Type": "application/json", "Authorization": try key()]
        let response = try await roundTrip(MailHTTPRequest("POST", info.apiPath, headers: headers, body: Data(question.serialized().utf8)),
                                           repeatable: repeatable, fresh: !repeatable)
        guard response.status == 200 else {
            // The session may have moved: it is read again before the next question.
            if response.status == 404 || response.status == 401 { stale = true }
            if response.status == 404, !info.namedElsewhere.isEmpty {
                throw JMAPError(.elsewhere, "\(address.host) says its mail is at \(info.namedElsewhere), and has nothing at that path itself. Kea only sends your password to the address you typed. If \(info.namedElsewhere) is your server, type it as the server address.")
            }
            throw refusal(response, doing: "answer")
        }
        guard let said = try? JSONValue.parse(response.body), let answers = said["methodResponses"]?.arrayValue else {
            throw JMAPError(.server, "\(address.host) gave an answer Kea cannot read.")
        }
        if let state = said["sessionState"]?.stringValue, !info.state.isEmpty, state != info.state { stale = true }
        return answers.compactMap { answer in
            guard let name = answer[0]?.stringValue, let args = answer[1] else { return nil }
            return (name, args)
        }
    }

    // MARK: Whole mails

    /// Fills a web address pattern: "{name}" becomes the value, with every character that could mean something made harmless.
    static func fill(_ pattern: String, _ values: [String: String]) -> String {
        var out = pattern
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        for (name, value) in values {
            out = out.replacingOccurrences(of: "{\(name)}", with: value.addingPercentEncoding(withAllowedCharacters: plain) ?? "")
        }
        return out
    }

    /// Fetches the bytes behind a blob: a mail's whole source.
    public func download(blob: String, longest: Int = 64 << 20) async throws -> Data {
        try await inOrder {
            let info = try await self.sessionNow()
            guard !info.downloadPath.isEmpty else { throw JMAPError(.server, "\(self.address.host) did not say where mail is fetched from.") }
            let target = Self.fill(info.downloadPath, ["accountId": info.account, "blobId": blob, "name": "mail.eml", "type": "message/rfc822"])
            let response = try await self.roundTrip(MailHTTPRequest("GET", target, headers: ["Accept": "*/*", "Authorization": try self.key()]), longest: longest)
            guard response.status == 200 else {
                if response.status == 404 { throw JMAPError(.method, "The server no longer has that mail.", type: "notFound") }
                throw self.refusal(response, doing: "hand over a mail")
            }
            return response.body
        }
    }

    /// Hands the server a new mail's source.
    /// - Returns: the name the server gave it (its blob).
    public func upload(_ data: Data, type: String = "message/rfc822") async throws -> String {
        try await inOrder {
            let info = try await self.sessionNow()
            guard !info.uploadPath.isEmpty else { throw JMAPError(.server, "\(self.address.host) did not say where mail is handed over.") }
            guard data.count <= info.mostUpload else { throw JMAPError(.method, "This mail is bigger than \(self.address.host) takes.", type: "tooLarge") }
            let target = Self.fill(info.uploadPath, ["accountId": info.account])
            let headers = ["Accept": Self.json, "Content-Type": type, "Authorization": try self.key()]
            let response = try await self.roundTrip(MailHTTPRequest("POST", target, headers: headers, body: data), longest: 1 << 20)
            guard (200..<300).contains(response.status) else { throw self.refusal(response, doing: "take a mail") }
            guard let blob = (try? JSONValue.parse(response.body))?["blobId"]?.stringValue, !blob.isEmpty else {
                throw JMAPError(.server, "\(self.address.host) took the mail but did not say under which name.")
            }
            return blob
        }
    }

    // MARK: News

    /// Listens for the server's word that mail changed. It comes back when the server ends the line, and throws when the line breaks.
    /// - Parameters:
    ///   - opened: called once, when the server has started to tell.
    ///   - changed: called each time the server says something changed.
    public func listen(opened: @Sendable () async -> Void, changed: @Sendable () async -> Void) async throws {
        let info = try await session()
        guard !info.eventPath.isEmpty else { throw JMAPError(.server, "\(address.host) does not tell of new mail by itself.") }
        let target = Self.fill(info.eventPath, ["types": "*", "closeafter": "no", "ping": "30"])
        let made = MailHTTPLine(try await link(address, .watch), hostHeader: address.hostHeader)
        watchLine?.close()
        watchLine = made
        defer {
            made.close()
            if watchLine === made { watchLine = nil }
        }
        let head = try await made.begin(MailHTTPRequest("GET", target, headers: ["Accept": "text/event-stream", "Cache-Control": "no-cache", "Authorization": try key()]))
        guard head.status == 200 else { throw refusal(head, doing: "tell of new mail") }
        guard head.headers["content-type"]?.lowercased().contains("text/event-stream") ?? false else {
            throw JMAPError(.server, "\(address.host) does not tell of new mail the way it said it would.")
        }
        await opened()
        var waiting = Data()
        var event = ""
        while let piece = try await made.piece() {
            waiting.append(piece)
            guard waiting.count <= 1 << 20 else { throw JMAPError(.server, "\(address.host) sent news Kea cannot read.") }
            while let end = waiting.firstIndex(of: 0x0A) {
                var raw = waiting[waiting.startIndex..<end]
                if raw.last == 0x0D { raw = raw.dropLast() }
                let text = String(decoding: raw, as: UTF8.self)
                waiting = Data(waiting[waiting.index(after: end)...])
                if text.isEmpty {
                    // An empty line ends one piece of news.
                    if event == "state" { await changed() }
                    event = ""
                } else if text.hasPrefix("event:") {
                    event = text.dropFirst(6).trimmingCharacters(in: .whitespaces)
                }
            }
        }
    }

    /// Ends the listening line, so `listen` comes back.
    public func stopListening() {
        watchLine?.close()
        watchLine = nil
    }
}
