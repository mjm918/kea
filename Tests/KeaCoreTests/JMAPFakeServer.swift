import Foundation
import XCTest
@testable import KeaCore

/// A pretend web server behind Kea's own line. A test hands it a function that answers each question.
final class FakeWeb: @unchecked Sendable {
    struct Asked: Sendable {
        var host: String
        var port: Int
        var wire: MailWire
        var method: String
        var target: String
        var headers: [String: String]
        var body: Data
    }

    struct Answer: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        /// Send the body in chunks, with no length said up front.
        var chunked = false
        /// Say no length at all and hang up after the body.
        var untilClose = false

        static func json(_ value: JSONValue, status: Int = 200) -> Answer {
            Answer(status: status, headers: ["Content-Type": "application/json"], body: Data(value.serialized().utf8))
        }

        static func status(_ status: Int, headers: [String: String] = [:]) -> Answer { Answer(status: status, headers: headers) }
    }

    private let lock = NSLock()
    private var heard: [Asked] = []
    private var opened: [String] = []
    private let answer: @Sendable (Asked) -> Answer
    /// Each line hangs up, without a word, after this many answers. Nil: lines stay up.
    var hangsUpAfter: Int?
    /// Lines to these servers cannot be opened at all.
    var unreachable: Set<String> = []

    init(_ answer: @escaping @Sendable (Asked) -> Answer) { self.answer = answer }

    /// Every question that reached a server, in order.
    var asked: [Asked] { lock.withLock { heard } }
    /// Every server a line was opened to: "host:port".
    var dialed: [String] { lock.withLock { opened } }

    var link: JMAPClient.LinkMaker {
        { [self] address, _ in
            let name = "\(address.host):\(address.port)"
            lock.withLock { opened.append(name) }
            if unreachable.contains(name) { throw MailLinkError("Could not connect to \(address.host) (port \(address.port)).") }
            return Line(self, address)
        }
    }

    /// What this server answers, without the question being noted: for a test that puts another server in front of it.
    func answerFor(_ asked: Asked) -> Answer { answer(asked) }

    fileprivate func take(_ asked: Asked) -> Answer {
        lock.withLock { heard.append(asked) }
        return answer(asked)
    }

    /// One line to the pretend server.
    final class Line: MailLink, @unchecked Sendable {
        private let web: FakeWeb
        private let address: JMAPAddress
        private let lock = NSLock()
        private var inbox = Data()
        private var outbox = Data()
        private var closed = false
        private var hungUp = false
        private var answers = 0

        init(_ web: FakeWeb, _ address: JMAPAddress) {
            self.web = web
            self.address = address
        }

        func write(_ data: Data) async throws {
            try lock.withLock {
                if closed { throw MailLinkError("The line is closed.") }
                // A server that hung up no longer hears anything, but the sender only finds out when it reads.
                if hungUp { return }
                inbox.append(data)
                while let asked = next() {
                    let answer = web.take(asked)
                    outbox.append(Self.bytes(answer))
                    answers += 1
                    if answer.untilClose || web.hangsUpAfter.map({ answers >= $0 }) == true { hungUp = true; break }
                }
            }
        }

        /// A whole question from what was written so far, when one is there.
        private func next() -> Asked? {
            guard let end = inbox.range(of: Data("\r\n\r\n".utf8)) else { return nil }
            let head = String(decoding: inbox[inbox.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let first = head[0].split(separator: " ").map(String.init)
            var headers: [String: String] = [:]
            for line in head.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let length = Int(headers["content-length"] ?? "0") ?? 0
            let rest = inbox[end.upperBound...]
            guard rest.count >= length else { return nil }
            let body = Data(rest.prefix(length))
            inbox = Data(rest.dropFirst(length))
            return Asked(host: address.host, port: address.port, wire: address.wire, method: first.first ?? "", target: first.count > 1 ? first[1] : "",
                         headers: headers, body: body)
        }

        private static func bytes(_ answer: Answer) -> Data {
            var head = "HTTP/1.1 \(answer.status) Whatever\r\n"
            for (name, value) in answer.headers { head += "\(name): \(value)\r\n" }
            var out = Data()
            if answer.untilClose {
                out.append(Data((head + "\r\n").utf8))
                out.append(answer.body)
            } else if answer.chunked {
                out.append(Data((head + "Transfer-Encoding: chunked\r\n\r\n").utf8))
                var left = answer.body
                while !left.isEmpty {
                    let piece = left.prefix(7)
                    left = Data(left.dropFirst(piece.count))
                    out.append(Data((String(piece.count, radix: 16) + ";note=1\r\n").utf8))
                    out.append(piece)
                    out.append(Data("\r\n".utf8))
                }
                out.append(Data("0\r\n\r\n".utf8))
            } else {
                out.append(Data((head + "Content-Length: \(answer.body.count)\r\n\r\n").utf8))
                out.append(answer.body)
            }
            return out
        }

        func read() async throws -> Data {
            let end = Date().addingTimeInterval(3)
            while true {
                let ready: Result<Data, MailLinkError>? = lock.withLock {
                    if closed { return .failure(MailLinkError("The line is closed.")) }
                    if !outbox.isEmpty {
                        // In small bites, so the reader has to put an answer together from several reads.
                        let bite = outbox.prefix(23)
                        outbox = Data(outbox.dropFirst(bite.count))
                        return .success(Data(bite))
                    }
                    if hungUp { return .failure(MailLinkError("The server closed the line.")) }
                    return nil
                }
                if let ready { return try ready.get() }
                if Date() > end { throw MailLinkError("The server did not answer in time.") }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
        }

        func startTLS() async throws {}

        func close() { lock.withLock { closed = true } }
    }
}

/// A pretend JMAP server that keeps its mail between questions, the way a real one does.
final class FakeJMAP: @unchecked Sendable {
    struct Mail {
        var id: String
        var blob: String
        var boxes: Set<String>
        var keywords: Set<String>
        var at: Date
        var raw: Data
    }

    private let lock = NSLock()
    private var mails: [String: Mail] = [:]
    private var blobs: [String: Data] = [:]
    private var log: [(state: Int, id: String, what: String)] = []
    private var state = 1
    private var counter = 0
    private var submitted: [(from: String, to: [String], mail: String)] = []

    var user = "ana"
    var password = "tanstaaf"
    /// The name the server thinks it has, which is what it writes into its session. Nil: the name it was asked under.
    var ownOrigin: String?
    var sends = true
    /// The server has forgotten how to list changes since older states.
    var forgotChanges = false
    /// The most mail one list question hands out.
    var pageLimit = 1000
    var boxes: [(id: String, name: String, role: String?)] = [
        ("b1", "Inbox", "inbox"), ("b2", "Sent", "sent"), ("b3", "Drafts", "drafts"), ("b4", "Trash", "trash"), ("b5", "Junk", "junk"), ("b6", "Archive", "archive"),
    ]

    // Weak: a session's background work can still ask after its test is over and this server is gone.
    // It is then told the server is away, as a real one that was shut down would say.
    lazy var web = FakeWeb { [weak self] asked in self?.answer(asked) ?? .status(503) }

    var all: [Mail] { lock.withLock { Array(mails.values) } }
    var sent: [(from: String, to: [String], mail: String)] { lock.withLock { submitted } }
    func mail(_ id: String) -> Mail? { lock.withLock { mails[id] } }

    /// Puts a mail into a folder, the way a delivery would.
    @discardableResult
    func deliver(_ raw: String, to box: String = "b1", at: Date = Date(), keywords: Set<String> = []) -> String {
        lock.withLock { add(Data(raw.replacingOccurrences(of: "\n", with: "\r\n").utf8), boxes: [box], keywords: keywords, at: at) }
    }

    /// Something another device did.
    func change(_ id: String, _ work: (inout Mail) -> Void) {
        lock.withLock {
            guard var mail = mails[id] else { return }
            work(&mail)
            mails[id] = mail
            note(id, "updated")
        }
    }

    func destroy(_ id: String) {
        lock.withLock {
            mails[id] = nil
            note(id, "destroyed")
        }
    }

    private func add(_ raw: Data, boxes: Set<String>, keywords: Set<String>, at: Date) -> String {
        counter += 1
        let id = "m\(counter)", blob = "blob\(counter)"
        blobs[blob] = raw
        mails[id] = Mail(id: id, blob: blob, boxes: boxes, keywords: keywords, at: at, raw: raw)
        note(id, "created")
        return id
    }

    private func note(_ id: String, _ what: String) {
        state += 1
        log.append((state, id, what))
    }

    // MARK: Answering

    private func answer(_ asked: FakeWeb.Asked) -> FakeWeb.Answer {
        let key = "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
        let path = asked.target.split(separator: "?").first.map(String.init) ?? asked.target
        if path == "/.well-known/jmap" { return .status(307, headers: ["Location": "/jmap/session"]) }
        guard asked.headers["authorization"] == key else { return .status(401) }
        let origin = ownOrigin ?? ((asked.wire == .tls ? "https://" : "http://") + asked.host + ":\(asked.port)")
        if path == "/jmap/session" {
            var capabilities: [String: JSONValue] = [JMAPClient.core: ["maxObjectsInGet": 500, "maxObjectsInSet": 500, "maxSizeUpload": 1_000_000], JMAPClient.mail: [:]]
            var account: [String: JSONValue] = [JMAPClient.mail: [:]]
            var primary: [String: JSONValue] = [JMAPClient.mail: "acc"]
            if sends {
                capabilities[JMAPClient.submission] = [:]
                account[JMAPClient.submission] = [:]
                primary[JMAPClient.submission] = "acc"
            }
            return .json([
                "capabilities": .object(capabilities), "username": .string(user), "state": "s1",
                "accounts": ["acc": ["name": .string(user), "accountCapabilities": .object(account)]],
                "primaryAccounts": .object(primary),
                "apiUrl": .string(origin + "/jmap/"), "downloadUrl": .string(origin + "/jmap/download/{accountId}/{blobId}/{name}?accept={type}"),
                "uploadUrl": .string(origin + "/jmap/upload/{accountId}/"), "eventSourceUrl": "",
            ])
        }
        if path.hasPrefix("/jmap/download/acc/") {
            let blob = path.split(separator: "/").dropFirst(3).first.map(String.init) ?? ""
            guard let data = lock.withLock({ blobs[blob] }) else { return .status(404) }
            return FakeWeb.Answer(headers: ["Content-Type": "message/rfc822"], body: data, chunked: true)
        }
        if path == "/jmap/upload/acc/", asked.method == "POST" {
            let blob: String = lock.withLock {
                counter += 1
                blobs["up\(counter)"] = asked.body
                return "up\(counter)"
            }
            return .json(["accountId": "acc", "blobId": .string(blob), "type": "message/rfc822", "size": .number(Double(asked.body.count))], status: 201)
        }
        guard path == "/jmap/", asked.method == "POST", let question = try? JSONValue.parse(asked.body) else { return .status(404) }
        var created: [String: String] = [:]
        let answers: [JSONValue] = (question["methodCalls"]?.arrayValue ?? []).map { call in
            let name = call[0]?.stringValue ?? "", args = call[1] ?? .null, tag = call[2] ?? ""
            let (said, result) = lock.withLock { method(name, args, &created) }
            return [.string(said), result, tag]
        }
        return .json(["methodResponses": .array(answers), "sessionState": "s1"])
    }

    private func json(_ mail: Mail) -> JSONValue {
        let message = MIMEMessage.parse(mail.raw)
        func people(_ list: [MailAddress]) -> JSONValue { .array(list.map { ["name": .string($0.name), "email": .string($0.address)] }) }
        var out: [String: JSONValue] = [
            "id": .string(mail.id), "blobId": .string(mail.blob), "threadId": .string("t" + mail.id),
            "mailboxIds": .object(Dictionary(uniqueKeysWithValues: mail.boxes.map { ($0, true) })),
            "keywords": .object(Dictionary(uniqueKeysWithValues: mail.keywords.map { ($0, true) })),
            "size": .number(Double(mail.raw.count)), "receivedAt": .string(JMAPSession.stamp(mail.at)),
            "messageId": .array((message.messageID.map { [$0] } ?? []).map { .string($0) }),
            "inReplyTo": .array((message.inReplyTo.map { [$0] } ?? []).map { .string($0) }),
            "references": .array(message.references.map { .string($0) }),
            "from": people(message.from), "to": people(message.to), "cc": people(message.cc), "replyTo": people(message.replyTo), "sender": people(message.sender),
            "subject": .string(message.subject), "hasAttachment": false,
        ]
        // Like one real server, the answer comes under a shorter name than was asked.
        for name in JMAPSession.headerNames {
            out["header:\(name):all"] = .array(message.headers(name).map { .string(" " + $0) })
        }
        return .object(out)
    }

    private func method(_ name: String, _ args: JSONValue, _ created: inout [String: String]) -> (String, JSONValue) {
        func strings(_ value: JSONValue?) -> [String] { (value?.arrayValue ?? []).compactMap(\.stringValue) }
        switch name {
        case "Mailbox/get":
            return (name, ["accountId": "acc", "state": "mb1", "notFound": [], "list": .array(boxes.map { box in
                ["id": .string(box.id), "name": .string(box.name), "parentId": .null, "role": box.role.map { .string($0) } ?? .null]
            })])
        case "Email/query":
            let filter = args["filter"]
            var list = mails.values.filter { mail in filter?["inMailbox"]?.stringValue.map { mail.boxes.contains($0) } ?? true }
            if let after = filter?["after"]?.stringValue.flatMap(JMAPSession.date) { list = list.filter { $0.at >= after } }
            if let before = filter?["before"]?.stringValue.flatMap(JMAPSession.date) { list = list.filter { $0.at < before } }
            list.sort { ($0.at, $0.id) > ($1.at, $1.id) }
            let position = args["position"]?.intValue ?? 0, asked = args["limit"]?.intValue ?? pageLimit
            let page = list.dropFirst(position).prefix(min(asked, pageLimit))
            var out: [String: JSONValue] = ["accountId": "acc", "queryState": "q", "position": .number(Double(position)), "ids": .array(page.map { .string($0.id) })]
            if asked > pageLimit { out["limit"] = .number(Double(pageLimit)) }
            return (name, .object(out))
        case "Email/get":
            let ids = strings(args["ids"])
            return (name, ["accountId": "acc", "state": .string(String(state)), "list": .array(ids.compactMap { mails[$0] }.map(json)),
                           "notFound": .array(ids.filter { mails[$0] == nil }.map { .string($0) })])
        case "Email/changes":
            guard let since = Int(args["sinceState"]?.stringValue ?? ""), !forgotChanges else {
                return ("error", ["type": "cannotCalculateChanges"])
            }
            var first: [String: String] = [:], last: [String: String] = [:], order: [String] = []
            for entry in log where entry.state > since {
                if first[entry.id] == nil { first[entry.id] = entry.what; order.append(entry.id) }
                last[entry.id] = entry.what
            }
            var made: [JSONValue] = [], changed: [JSONValue] = [], gone: [JSONValue] = []
            for id in order {
                if last[id] == "destroyed" { if first[id] != "created" { gone.append(.string(id)) } }
                else if first[id] == "created" { made.append(.string(id)) } else { changed.append(.string(id)) }
            }
            return (name, ["accountId": "acc", "oldState": .string(String(since)), "newState": .string(String(state)), "hasMoreChanges": false,
                           "created": .array(made), "updated": .array(changed), "destroyed": .array(gone)])
        case "Email/set":
            var updated: [String: JSONValue] = [:], notUpdated: [String: JSONValue] = [:], destroyed: [JSONValue] = [], notDestroyed: [String: JSONValue] = [:]
            for (id, patch) in args["update"]?.objectValue ?? [:] {
                guard var mail = mails[id] else { notUpdated[id] = ["type": "notFound"]; continue }
                for (path, value) in patch.objectValue ?? [:] {
                    let parts = path.split(separator: "/", maxSplits: 1).map(String.init)
                    guard parts.count == 2 else { continue }
                    let on = value.boolValue == true
                    if parts[0] == "keywords" { if on { mail.keywords.insert(parts[1]) } else { mail.keywords.remove(parts[1]) } }
                    if parts[0] == "mailboxIds" { if on { mail.boxes.insert(parts[1]) } else { mail.boxes.remove(parts[1]) } }
                }
                guard !mail.boxes.isEmpty, mail.boxes.allSatisfy({ box in boxes.contains { $0.id == box } }) else {
                    notUpdated[id] = ["type": "invalidProperties", "properties": ["mailboxIds"]]
                    continue
                }
                mails[id] = mail
                note(id, "updated")
                updated[id] = .null
            }
            for id in strings(args["destroy"]) {
                guard mails[id] != nil else { notDestroyed[id] = ["type": "notFound"]; continue }
                mails[id] = nil
                note(id, "destroyed")
                destroyed.append(.string(id))
            }
            return (name, ["accountId": "acc", "newState": .string(String(state)), "updated": .object(updated), "notUpdated": .object(notUpdated),
                           "destroyed": .array(destroyed), "notDestroyed": .object(notDestroyed)])
        case "Email/import":
            var made: [String: JSONValue] = [:], notMade: [String: JSONValue] = [:]
            for (key, item) in args["emails"]?.objectValue ?? [:] {
                guard let raw = item["blobId"]?.stringValue.flatMap({ blobs[$0] }) else { notMade[key] = ["type": "invalidProperties"]; continue }
                let id = add(raw, boxes: Set(item["mailboxIds"]?.objectValue?.keys.map { $0 } ?? []),
                             keywords: Set(item["keywords"]?.objectValue?.keys.map { $0 } ?? []), at: Date())
                created[key] = id
                made[key] = ["id": .string(id), "blobId": .string(mails[id]?.blob ?? "")]
            }
            return (name, ["accountId": "acc", "created": .object(made), "notCreated": .object(notMade)])
        case "Identity/get":
            return (name, ["accountId": "acc", "state": "i1", "notFound": [], "list": [["id": "id1", "name": "Ana Reyes", "email": .string("\(user)@example.org")]]])
        case "EmailSubmission/set":
            var made: [String: JSONValue] = [:], notMade: [String: JSONValue] = [:]
            for (key, item) in args["create"]?.objectValue ?? [:] {
                var mail = item["emailId"]?.stringValue ?? ""
                if mail.hasPrefix("#") { mail = created[String(mail.dropFirst())] ?? "" }
                let to = strings(.array((item["envelope"]?["rcptTo"]?.arrayValue ?? []).compactMap { $0["email"] }))
                guard mails[mail] != nil, !to.isEmpty, !to.contains(where: { $0.hasSuffix("@nowhere.invalid") }) else {
                    notMade[key] = ["type": "invalidRecipients", "invalidRecipients": .array(to.map { .string($0) }), "description": "No such place."]
                    continue
                }
                submitted.append((item["envelope"]?["mailFrom"]?["email"]?.stringValue ?? "", to, mail))
                made[key] = ["id": .string("sub" + mail)]
            }
            return (name, ["accountId": "acc", "created": .object(made), "notCreated": .object(notMade)])
        default:
            return ("error", ["type": "unknownMethod"])
        }
    }
}
