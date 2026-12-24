import Foundation
import XCTest
@testable import KeaCore

final class JMAPTests: XCTestCase {
    // MARK: The address a person types

    func testAnAddressIsReadTheWayItIsTyped() {
        XCTAssertEqual(JMAPAddress.parse("https://mail.example.org"), JMAPAddress(wire: .tls, host: "mail.example.org", port: 443))
        XCTAssertEqual(JMAPAddress.parse("mail.example.org"), JMAPAddress(wire: .tls, host: "mail.example.org", port: 443), "no scheme means https")
        XCTAssertEqual(JMAPAddress.parse("  HTTPS://Mail.Example.org/  "), JMAPAddress(wire: .tls, host: "mail.example.org", port: 443))
        XCTAssertEqual(JMAPAddress.parse("https://mail.example.org:8443/jmap/session"), JMAPAddress(wire: .tls, host: "mail.example.org", port: 8443, path: "/jmap/session"))
        // Plain http is allowed, and it is known to be open.
        XCTAssertEqual(JMAPAddress.parse("http://192.168.1.20:8080"), JMAPAddress(wire: .open, host: "192.168.1.20", port: 8080))
        XCTAssertEqual(JMAPAddress.parse("http://mail.example.org"), JMAPAddress(wire: .open, host: "mail.example.org", port: 80))
        XCTAssertEqual(JMAPAddress.parse("http://127.0.0.1:18790")?.wire, .plain, "this Mac itself is not \"in the open\"")
        XCTAssertEqual(JMAPAddress.parse("http://[::1]:8080")?.host, "::1")
    }

    func testWhatIsNotAServerAddressIsRefused() {
        for typed in ["", "   ", "ftp://mail.example.org", "https://", "https://ana:secret@mail.example.org", "https://ana@mail.example.org",
                      "mail example org", "https://mail.example.org:99999", "file:///etc/passwd"] {
            XCTAssertNil(JMAPAddress.parse(typed), typed)
        }
    }

    func testAnAddressGoesBackToTextAsTyped() {
        for typed in ["https://mail.example.org", "http://192.168.1.20:8080", "https://mail.example.org:8443/jmap/session", "http://[::1]:8080"] {
            XCTAssertEqual(JMAPAddress.parse(typed)?.text, typed)
        }
        XCTAssertEqual(JMAPAddress.parse("https://mail.example.org:443")?.text, "https://mail.example.org")
        XCTAssertEqual(JMAPAddress.parse("http://[::1]:8080")?.hostHeader, "[::1]:8080")
    }

    func testOnlyTheTypedServerCountsAsHere() throws {
        let typed = try XCTUnwrap(JMAPAddress.parse("https://mail.example.org"))
        XCTAssertEqual(typed.place(of: "/jmap/api")?.here, true)
        XCTAssertEqual(typed.place(of: "https://mail.example.org/jmap/api")?.path, "/jmap/api")
        XCTAssertEqual(typed.place(of: "https://MAIL.example.org:443/jmap/api")?.here, true)
        XCTAssertEqual(typed.place(of: "https://mail.example.org/d/{accountId}/{blobId}?type={type}")?.path, "/d/{accountId}/{blobId}?type={type}")
        // Another name, another port, or no encryption: not here.
        XCTAssertEqual(typed.place(of: "https://other.example.org/jmap/api")?.here, false)
        XCTAssertEqual(typed.place(of: "https://mail.example.org:8443/jmap/api")?.here, false)
        XCTAssertEqual(typed.place(of: "http://mail.example.org/jmap/api")?.here, false, "never from https down to http")
        XCTAssertEqual(typed.place(of: "https://mail.example.org.evil.example/jmap/api")?.here, false)
        XCTAssertEqual(typed.place(of: "https://evil.example/https://mail.example.org/")?.here, false)
        // Tricks with a name before an @, and things that are no web address.
        XCTAssertNil(typed.place(of: "https://mail.example.org@evil.example/jmap"))
        XCTAssertNil(typed.place(of: "//evil.example/jmap"))
        XCTAssertNil(typed.place(of: "javascript:alert(1)"))
        XCTAssertNil(typed.place(of: "/jmap/a b"))
    }

    func testAPatternIsFilledWithHarmlessText() {
        let filled = JMAPClient.fill("/d/{accountId}/{blobId}/{name}?accept={type}", ["accountId": "a/../b", "blobId": "x y?z#&=", "name": "mail.eml", "type": "message/rfc822"])
        XCTAssertEqual(filled, "/d/a%2F..%2Fb/x%20y%3Fz%23%26%3D/mail.eml?accept=message%2Frfc822")
        XCTAssertTrue(MailHTTPLine.isTarget(filled))
    }

    // MARK: The web line

    private func line(_ web: FakeWeb, _ typed: String = "http://127.0.0.1:8080") async throws -> MailHTTPLine {
        let address = try XCTUnwrap(JMAPAddress.parse(typed))
        return MailHTTPLine(try await web.link(address, .work), hostHeader: address.hostHeader)
    }

    func testAnAnswerIsReadWhateverWayItsLengthIsSaid() async throws {
        let text = String(repeating: "Mail over the web. ", count: 40)
        for way in ["counted", "chunked", "untilClose"] {
            let web = FakeWeb { _ in FakeWeb.Answer(headers: ["X-Way": way], body: Data(text.utf8), chunked: way == "chunked", untilClose: way == "untilClose") }
            let line = try await line(web)
            let answer = try await line.send(MailHTTPRequest("GET", "/thing"))
            XCTAssertEqual(answer.status, 200, way)
            XCTAssertEqual(String(decoding: answer.body, as: UTF8.self), text, way)
            XCTAssertEqual(answer.headers["x-way"], way)
            XCTAssertEqual(line.reusable, way != "untilClose", "a line whose answer ended by hanging up cannot be used again")
        }
    }

    func testOneLineCarriesManyQuestions() async throws {
        let web = FakeWeb { asked in FakeWeb.Answer(body: Data("you asked \(asked.target)".utf8)) }
        let line = try await line(web)
        for index in 0..<5 {
            let answer = try await line.send(MailHTTPRequest("POST", "/q\(index)", headers: ["Content-Type": "text/plain"], body: Data("hello \(index)".utf8)))
            XCTAssertEqual(String(decoding: answer.body, as: UTF8.self), "you asked /q\(index)")
        }
        XCTAssertEqual(web.dialed.count, 1)
        XCTAssertEqual(web.asked.map { String(decoding: $0.body, as: UTF8.self) }, (0..<5).map { "hello \($0)" })
        XCTAssertEqual(web.asked.first?.headers["host"], "127.0.0.1:8080")
        XCTAssertEqual(web.asked.first?.headers["accept-encoding"], "identity")
    }

    func testNothingCanSmuggleASecondHeaderOrQuestionIn() async throws {
        let web = FakeWeb { _ in .status(200) }
        let line = try await line(web)
        for target in ["/a b", "/a\r\nX-Evil: 1", "no-slash", "/ä", "/a\tb"] {
            do {
                _ = try await line.send(MailHTTPRequest("GET", target))
                XCTFail("\(target) must not go on the line")
            } catch {}
        }
        for (name, value) in [("X-Fine", "a\r\nX-Evil: 1"), ("X Bad", "1"), ("X-Fine", "a\nb"), ("X:Bad", "1")] {
            do {
                _ = try await line.send(MailHTTPRequest("GET", "/ok", headers: [name: value]))
                XCTFail("\(name): \(value) must not go on the line")
            } catch {}
        }
        XCTAssertEqual(web.asked.count, 0, "nothing reached the server")
    }

    func testAnAnswerThatIsTooBigOrPackedIsRefused() async throws {
        let big = FakeWeb { _ in FakeWeb.Answer(body: Data(repeating: 65, count: 5000), chunked: true) }
        do {
            _ = try await line(big).send(MailHTTPRequest("GET", "/big"), longest: 1000)
            XCTFail("an answer over the limit is not taken")
        } catch {}
        let packed = FakeWeb { _ in FakeWeb.Answer(headers: ["Content-Encoding": "gzip"], body: Data([0x1F, 0x8B])) }
        do {
            _ = try await line(packed).send(MailHTTPRequest("GET", "/packed"))
            XCTFail("a packed answer is not read as if it were text")
        } catch {}
    }

    // MARK: Signing in, and where the password may go

    private func client(_ web: FakeWeb, _ typed: String, user: String = "ana", secret: String = "tanstaaf", token: Bool = false) throws -> JMAPClient {
        JMAPClient(address: try XCTUnwrap(JMAPAddress.parse(typed)), user: user, secret: secret, token: token, link: web.link)
    }

    func testTheSessionIsFoundAtTheUsualPlace() async throws {
        let server = FakeJMAP()
        let client = try client(server.web, "https://mail.example.org")
        let info = try await client.session()
        XCTAssertEqual(info.apiPath, "/jmap/")
        XCTAssertEqual(info.account, "acc")
        XCTAssertTrue(info.canSend)
        XCTAssertEqual(info.username, "ana")
        XCTAssertEqual(info.namedElsewhere, "")
        XCTAssertEqual(server.web.asked.map(\.target), ["/.well-known/jmap", "/jmap/session"], "the usual place pointed at the real one, on the same server")
        XCTAssertEqual(Set(server.web.dialed), ["mail.example.org:443"])
        // Asked again, it is not fetched again.
        _ = try await client.session()
        XCTAssertEqual(server.web.asked.count, 2)
    }

    func testAServerWithoutTheUsualPlaceIsStillFound() async throws {
        let server = FakeJMAP()
        let inner = server.web
        let web = FakeWeb { asked in asked.target == "/.well-known/jmap" ? .status(404) : inner.answerFor(asked) }
        let info = try await client(web, "http://192.168.1.20:8080").session()
        XCTAssertEqual(info.apiPath, "/jmap/")
        XCTAssertEqual(web.asked.map(\.target), ["/.well-known/jmap", "/jmap/session"])
    }

    func testAWrongPasswordIsASignInProblem() async throws {
        let server = FakeJMAP()
        do {
            _ = try await client(server.web, "https://mail.example.org", secret: "wrong").session()
            XCTFail("a wrong password does not sign in")
        } catch let error as JMAPError {
            XCTAssertEqual(error.kind, .signIn)
            XCTAssertFalse(error.message.contains("wrong"), "the password is never repeated in a message")
        }
    }

    func testANoLaterOnIsNotTakenForAWrongPassword() async throws {
        // A full quota answers "not allowed" too. That must not make Kea ask for the password again.
        let server = FakeJMAP()
        let inner = server.web
        let web = FakeWeb { asked in
            asked.target.hasPrefix("/jmap/upload/") ? .json(["type": "about:blank", "status": 403, "detail": "You have exceeded the upload quota."], status: 403) : inner.answerFor(asked)
        }
        let client = try client(web, "https://mail.example.org")
        do {
            _ = try await client.upload(Data("x".utf8))
            XCTFail("the server refused it")
        } catch let error as JMAPError {
            XCTAssertEqual(error.kind, .server)
            XCTAssertTrue(error.message.contains("exceeded the upload quota"), "the server's own words are passed on")
        }
        // At the door, "not allowed" is about the sign-in.
        let shut = FakeWeb { _ in .status(403) }
        do {
            _ = try await self.client(shut, "https://mail.example.org").session()
            XCTFail("not let in")
        } catch let error as JMAPError {
            XCTAssertEqual(error.kind, .signIn)
        }
    }

    func testAWebServerThatIsNoMailServerIsSaidSo() async throws {
        let web = FakeWeb { _ in FakeWeb.Answer(headers: ["Content-Type": "text/html"], body: Data("<html>Welcome to nginx</html>".utf8)) }
        do {
            _ = try await client(web, "https://www.example.org").session()
            XCTFail("a web page is not a session")
        } catch let error as JMAPError {
            XCTAssertEqual(error.kind, .notJMAP)
        }
    }

    func testThePasswordIsNotCarriedToAnotherServer() async throws {
        // The typed server sends Kea on to another one. Kea stops, and says where it was sent.
        let web = FakeWeb { asked in
            asked.host == "mail.example.org" ? .status(307, headers: ["Location": "https://elsewhere.example/jmap/session"]) : .json(["apiUrl": "/x"])
        }
        do {
            _ = try await client(web, "https://mail.example.org").session()
            XCTFail("another server is not followed")
        } catch let error as JMAPError {
            XCTAssertEqual(error.kind, .elsewhere)
            XCTAssertTrue(error.message.contains("https://elsewhere.example/jmap/session"), "the person is told which address to type if it is theirs")
        }
        XCTAssertEqual(Set(web.dialed), ["mail.example.org:443"], "no line was even opened to the other server")
        XCTAssertFalse(web.asked.contains { $0.host != "mail.example.org" })
    }

    func testThePasswordNeverGoesFromHTTPSDownToHTTP() async throws {
        let web = FakeWeb { _ in .status(302, headers: ["Location": "http://mail.example.org/jmap/session"]) }
        do {
            _ = try await client(web, "https://mail.example.org").session()
            XCTFail("the open line is not followed")
        } catch let error as JMAPError {
            XCTAssertEqual(error.kind, .elsewhere)
        }
        XCTAssertEqual(Set(web.dialed), ["mail.example.org:443"])
    }

    func testAServerThatNamesAnotherServerInItsSessionIsStillAskedWhereItWasTyped() async throws {
        // A server behind a home router often believes it has another name than the one it is reached under.
        let server = FakeJMAP()
        server.ownOrigin = "https://mail.fernhill.example"
        server.deliver("From: Tom Baker <tom@example.org>\nTo: ana@example.org\nSubject: Hello\nMessage-ID: <1@example.org>\n\nHi Ana.\n")
        let client = try client(server.web, "http://192.168.1.20:8080")
        let info = try await client.session()
        XCTAssertEqual(info.namedElsewhere, "https://mail.fernhill.example")
        XCTAssertEqual(info.apiPath, "/jmap/")
        let boxes = try await client.ask("Mailbox/get", ["accountId": .string(info.account), "ids": .null])
        XCTAssertEqual(boxes["list"]?.arrayValue?.count, 6)
        let mail = try XCTUnwrap(server.all.first)
        let raw = try await client.download(blob: mail.blob)
        XCTAssertTrue(String(decoding: raw, as: UTF8.self).contains("Hi Ana."))
        XCTAssertEqual(Set(server.web.dialed), ["192.168.1.20:8080"], "every question went to the typed server, and none to the name in the session")
    }

    func testARedirectOnAQuestionIsNotFollowed() async throws {
        let server = FakeJMAP()
        let inner = server.web
        let web = FakeWeb { asked in
            asked.method == "POST" ? .status(307, headers: ["Location": "https://elsewhere.example/jmap/"]) : inner.answerFor(asked)
        }
        let client = try client(web, "https://mail.example.org")
        do {
            _ = try await client.ask("Mailbox/get", ["accountId": "acc", "ids": .null])
            XCTFail("a question is never sent on to another server")
        } catch let error as JMAPError {
            XCTAssertEqual(error.kind, .elsewhere)
        }
        XCTAssertEqual(Set(web.dialed), ["mail.example.org:443"])
    }

    func testATokenGoesAsATokenAndOnlyInTheHeader() async throws {
        let web = FakeWeb { asked in
            asked.headers["authorization"] == "Bearer fmu1-abc.DEF_123" ? .json([
                "apiUrl": "/api", "accounts": ["a1": ["accountCapabilities": [JMAPClient.mail: [:]]]], "primaryAccounts": [JMAPClient.mail: "a1"], "capabilities": [JMAPClient.core: [:]],
            ]) : .status(401)
        }
        let info = try await client(web, "https://mail.example.org/session", secret: "fmu1-abc.DEF_123", token: true).session()
        XCTAssertEqual(info.account, "a1")
        XCTAssertFalse(info.canSend)
        XCTAssertFalse(web.asked.contains { $0.target.contains("fmu1") }, "a token is never written into an address")
        // A token that could start a second header is refused before anything is sent.
        let evil = FakeWeb { _ in .status(200) }
        do {
            _ = try await client(evil, "https://mail.example.org", secret: "abc\r\nX-Evil: 1", token: true).session()
            XCTFail("such a token is not sent")
        } catch let error as JMAPError {
            XCTAssertEqual(error.kind, .signIn)
        }
        XCTAssertEqual(evil.dialed.count, 0)
    }

    func testAQuestionOnALineTheServerHungUpIsAskedAgainButASendIsNot() async throws {
        let server = FakeJMAP()
        server.web.hangsUpAfter = 2   // the session takes two answers; after that each line is dead without a word
        let client = try client(server.web, "https://mail.example.org")
        _ = try await client.session()
        // Asking twice does no harm: the question goes out again on a new line.
        let boxes = try await client.ask("Mailbox/get", ["accountId": "acc", "ids": .null])
        XCTAssertEqual(boxes["list"]?.arrayValue?.count, 6)
        // A send that could go out twice is never asked on a line that sat idle: it gets a new line from the start.
        let before = server.web.dialed.count
        _ = try await client.call([("Mailbox/get", ["accountId": "acc", "ids": .null])], sending: true, repeatable: false)
        XCTAssertEqual(server.web.dialed.count, before + 1)
        XCTAssertEqual(server.web.asked.filter { $0.method == "POST" }.count, 2, "each question reached the server exactly once")
    }

    // MARK: A whole account

    private func mailStore() -> MailStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-jmap-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return MailStore(folder: folder, key: MailSeal.newKey())
    }

    private func session(_ server: FakeJMAP, _ store: MailStore, typed: String = "https://mail.example.org", heard: JMAPLiveTests.Heard = .init()) throws -> JMAPSession {
        let address = try XCTUnwrap(JMAPAddress.parse(typed))
        var account = MailAccount(name: "Fernhill", address: "ana@example.org", displayName: "Ana Reyes", user: server.user,
                                  imapHost: address.host, imapPort: address.port, imapWire: address.wire, smtpHost: "", smtpPort: 0, server: .jmap)
        account.jmapPath = address.path
        let password = server.password
        return JMAPSession(account: account, store: store, own: ["ana@example.org"], secret: { MailSecret(password: password) },
                           link: server.web.link, changed: { heard.add($0) })
    }

    private func rows(_ store: MailStore, _ account: String, _ box: String) -> [MailRow] {
        store.uids(account: account, mailbox: box).compactMap { store.message(account: account, mailbox: box, uid: $0) }
    }

    private func letter(_ subject: String, from: String = "Tom Baker <tom@example.org>", extra: String = "") -> String {
        "From: \(from)\nTo: Ana Reyes <ana@example.org>\nSubject: \(subject)\nMessage-ID: <\(UUID().uuidString)@example.org>\n\(extra)\nAbout \(subject).\n"
    }

    func testAnAccountIsFilledThenKeptInStepWithSmallQuestions() async throws {
        let server = FakeJMAP()
        let first = server.deliver(letter("Lunch on Friday?"), at: Date().addingTimeInterval(-3600))
        server.deliver(letter("The weekly letter", from: "Fernhill News <news@example.org>", extra: "List-Unsubscribe: <https://example.org/leave>\nList-Id: <news.example.org>\n"),
                       at: Date().addingTimeInterval(-7200))
        server.deliver(letter("What I sent", from: "Ana Reyes <ana@example.org>"), to: "b2", keywords: ["$seen"])
        let store = mailStore(), heard = JMAPLiveTests.Heard()
        let session = try session(server, store, heard: heard)
        let id = session.account.id
        await session.sync()
        XCTAssertEqual(heard.lastStatus, .idle)
        XCTAssertEqual(store.mailboxes(account: id).map(\.role).sorted(), ["archive", "drafts", "inbox", "junk", "sent", "trash"])

        var inbox = rows(store, id, "b1")
        XCTAssertEqual(inbox.map(\.subject).sorted(), ["Lunch on Friday?", "The weekly letter"])
        let lunch = try XCTUnwrap(inbox.first { $0.subject == "Lunch on Friday?" })
        XCTAssertEqual(lunch.from, MailPerson(name: "Tom Baker", address: "tom@example.org"))
        XCTAssertTrue(lunch.hasBody)
        XCTAssertFalse(lunch.mine)
        XCTAssertNotNil(inbox.first { $0.subject == "The weekly letter" }?.headers["list-unsubscribe"])
        XCTAssertEqual(rows(store, id, "b2").first?.mine, true, "mail in Sent is yours")
        XCTAssertEqual(rows(store, id, "b2").first?.seen, true)
        XCTAssertEqual(heard.newMail, [])

        // Nothing changed: the next visit is one small question, and no folder is read again.
        let before = server.web.asked.count
        await session.sync()
        let asked = server.web.asked.dropFirst(before).compactMap { try? JSONValue.parse($0.body) }.flatMap { $0["methodCalls"]?.arrayValue ?? [] }.compactMap { $0[0]?.stringValue }
        XCTAssertEqual(asked, ["Mailbox/get", "Email/changes"])

        // A new mail, a mail read on another device, and one deleted there.
        heard.clear()
        server.deliver(letter("One more thing"))
        server.change(first) { $0.keywords.insert("$seen") }
        let gone = try XCTUnwrap(server.all.first { String(decoding: $0.raw, as: UTF8.self).contains("weekly letter") }?.id)
        server.destroy(gone)
        await session.sync()
        inbox = rows(store, id, "b1")
        XCTAssertEqual(inbox.map(\.subject).sorted(), ["Lunch on Friday?", "One more thing"])
        XCTAssertEqual(inbox.first { $0.subject == "Lunch on Friday?" }?.seen, true)
        XCTAssertEqual(heard.newMail, inbox.filter { $0.subject == "One more thing" }.map(\.id), "only the mail that came is news, not the one that was read")
        await session.stop()
    }

    func testOldMailComesInTheListsFirstThenTheText() async throws {
        let server = FakeJMAP()
        // More mail than the first visit takes, all of it from long ago.
        let count = MailSession.firstWindowLeast + 40
        for index in 0..<count {
            server.deliver(letter("Old \(index)"), at: Date().addingTimeInterval(-Double(200 + count - index) * 86400))
        }
        server.deliver(letter("Sent long ago", from: "Ana Reyes <ana@example.org>"), to: "b2", at: Date().addingTimeInterval(-900 * 86400), keywords: ["$seen"])
        let store = mailStore(), heard = JMAPLiveTests.Heard()
        let session = try session(server, store, heard: heard)
        let id = session.account.id
        // Before the first visit there is nothing to walk back from.
        var step = await session.walkOld(count: 25, take: true, texts: true)
        XCTAssertEqual(step, MailOldStep(more: true, failed: true))
        await session.sync()
        XCTAssertEqual(rows(store, id, "b1").count, MailSession.firstWindowLeast)
        XCTAssertNil(rows(store, id, "b1").first { $0.subject == "Old 0" })
        let withText = rows(store, id, "b1").filter(\.hasBody).count
        XCTAssertLessThan(withText, MailSession.firstWindowLeast, "the first visit takes the text of the newest mail only")

        // Not wanted: nothing is asked.
        let asked = server.web.asked.count
        step = await session.walkOld(count: 25, take: false, texts: true)
        XCTAssertEqual(step, MailOldStep())
        XCTAssertEqual(server.web.asked.count, asked)

        // The lists, without the text (the day's share of the line is used up).
        var listed = 0, steps = 0
        repeat {
            step = await session.walkOld(count: 25, take: true, texts: false)
            XCTAssertFalse(step.failed)
            XCTAssertEqual(step.texts, 0)
            listed += step.listed
            steps += 1
        } while step.more && steps < 20
        XCTAssertEqual(listed, 40)
        XCTAssertEqual(steps, 3, "two steps of 25 and 15, and one that finds nothing more")
        XCTAssertEqual(rows(store, id, "b1").count, count)
        XCTAssertEqual(Set(rows(store, id, "b1").map(\.subject)).count, count, "no mail twice")
        XCTAssertEqual(rows(store, id, "b1").filter(\.hasBody).count, withText)

        // Then the text, the newest first.
        step = await session.walkOld(count: 25, take: true, texts: true)
        XCTAssertEqual(step.texts, 25)
        XCTAssertGreaterThan(step.bytes, 0)
        XCTAssertTrue(step.more)
        let stillBare = rows(store, id, "b1").filter { !$0.hasBody }.map(\.date)
        let newestBare = try XCTUnwrap(stillBare.max())
        XCTAssertTrue(rows(store, id, "b1").filter(\.hasBody).allSatisfy { $0.date > newestBare }, "no mail got its text before a newer one")
        steps = 0
        repeat {
            step = await session.walkOld(count: 25, take: true, texts: true)
            steps += 1
        } while step.more && steps < 40
        XCTAssertEqual(rows(store, id, "b1").filter { !$0.hasBody }.count, 0)
        XCTAssertEqual(store.held(smallerThan: MailSession.biggestUnasked).noText, 0)
        XCTAssertEqual(store.held(smallerThan: MailSession.biggestUnasked).mails, count + 1)
        XCTAssertEqual(heard.newMail, [], "old mail is not news")
        XCTAssertNotNil(store.threads(.search("Old 0"), limit: 5).first { $0.latest.subject == "Old 0" }, "the oldest mail is found by its words")

        // All done: nothing more is asked for, and a mail the server lost does not stall the rest.
        step = await session.walkOld(count: 25, take: true, texts: true)
        XCTAssertEqual(step, MailOldStep())
        await session.stop()
    }

    func testWhatIsDoneHereIsToldToTheServer() async throws {
        let server = FakeJMAP()
        let one = server.deliver(letter("Keep me"))
        let two = server.deliver(letter("File me"))
        let three = server.deliver(letter("Bin me"), to: "b4")
        let store = mailStore()
        let session = try session(server, store)
        let id = session.account.id
        await session.sync()
        let keep = try XCTUnwrap(rows(store, id, "b1").first { $0.subject == "Keep me" })
        let file = try XCTUnwrap(rows(store, id, "b1").first { $0.subject == "File me" })
        let bin = try XCTUnwrap(rows(store, id, "b4").first)

        store.addPending(account: id, mailbox: "b1", uid: keep.uid, kind: "flag+", argument: "\\Seen")
        store.addPending(account: id, mailbox: "b1", uid: keep.uid, kind: "flag+", argument: "\\Flagged")
        store.addPending(account: id, mailbox: "b1", uid: file.uid, kind: "move", argument: "b6")
        store.removeNow(ids: [file.id])
        store.addPending(account: id, mailbox: "b4", uid: bin.uid, kind: "delete")
        store.removeNow(ids: [bin.id])
        // A flag no JMAP server has a word for is dropped, and blocks nothing.
        store.addPending(account: id, mailbox: "b1", uid: keep.uid, kind: "flag+", argument: "\\Deleted")
        await session.flush()

        XCTAssertEqual(server.mail(one)?.keywords, ["$seen", "$flagged"])
        XCTAssertEqual(server.mail(two)?.boxes, ["b6"], "moved, not copied")
        XCTAssertNil(server.mail(three), "a mail that sat nowhere else is gone for good")
        XCTAssertEqual(store.pending(account: id).count, 0)
        XCTAssertEqual(rows(store, id, "b6").map(\.subject), ["File me"], "the moved mail shows in its new folder")
        XCTAssertEqual(rows(store, id, "b1").map(\.subject), ["Keep me"])
        XCTAssertEqual(rows(store, id, "b1").first?.flagged, true)
        await session.stop()
    }

    func testAMailInTwoFoldersIsOnlyTakenOutOfOneWhenDeleted() async throws {
        let server = FakeJMAP()
        let both = server.deliver(letter("In two places"))
        server.change(both) { $0.boxes = ["b1", "b6"] }
        let store = mailStore()
        let session = try session(server, store)
        let id = session.account.id
        await session.sync()
        let here = try XCTUnwrap(rows(store, id, "b1").first)
        XCTAssertEqual(rows(store, id, "b6").first?.uid, here.uid, "one mail, one number, a row in each folder")
        store.addPending(account: id, mailbox: "b1", uid: here.uid, kind: "delete")
        store.removeNow(ids: [here.id])
        await session.flush()
        XCTAssertEqual(server.mail(both)?.boxes, ["b6"], "it still sits in the other folder")
        XCTAssertEqual(rows(store, id, "b1").count, 0)
        XCTAssertEqual(rows(store, id, "b6").count, 1)
        await session.stop()
    }

    func testAServerThatForgotWhatChangedIsReadAgainWithoutDoubles() async throws {
        let server = FakeJMAP()
        let stays = server.deliver(letter("Stays"))
        let goes = server.deliver(letter("Goes"))
        let store = mailStore()
        let session = try session(server, store)
        let id = session.account.id
        await session.sync()
        XCTAssertEqual(rows(store, id, "b1").count, 2)

        server.forgotChanges = true
        server.destroy(goes)
        server.change(stays) { $0.keywords.insert("$flagged") }
        server.deliver(letter("Came meanwhile"))
        await session.sync()
        XCTAssertEqual(rows(store, id, "b1").map(\.subject).sorted(), ["Came meanwhile", "Stays"])
        XCTAssertEqual(rows(store, id, "b1").first { $0.subject == "Stays" }?.flagged, true)

        // Once the server lists changes again, the small question works from where the big read ended.
        server.forgotChanges = false
        server.deliver(letter("And later"))
        await session.sync()
        XCTAssertEqual(rows(store, id, "b1").map(\.subject).sorted(), ["And later", "Came meanwhile", "Stays"])
        await session.stop()
    }

    func testAServerThatHandsOutSmallPagesIsReadToTheEnd() async throws {
        let server = FakeJMAP()
        server.pageLimit = 7
        for index in 0..<40 { server.deliver(letter("Mail \(index)"), at: Date().addingTimeInterval(Double(index - 100) * 60)) }
        let store = mailStore()
        let session = try session(server, store)
        await session.sync()
        XCTAssertEqual(Set(rows(store, session.account.id, "b1").map(\.subject)).count, 40)
        await session.stop()
    }

    func testFoldersWithoutASayOnWhatTheyAreForGoByTheirNames() {
        let boxes = JMAPSession.boxes([
            ["id": "1", "name": "INBOX", "role": .null], ["id": "2", "name": "Sent Items"], ["id": "3", "name": "Spam"],
            ["id": "4", "name": "Trash", "parentId": "9"], ["id": "5", "name": "Deleted Items"], ["id": "6", "name": "Projects"],
        ], account: "a")
        XCTAssertEqual(boxes.first { $0.path == "1" }?.role, "inbox")
        XCTAssertEqual(boxes.first { $0.path == "2" }?.role, "sent")
        XCTAssertEqual(boxes.first { $0.path == "3" }?.role, "junk")
        XCTAssertEqual(boxes.first { $0.path == "4" }?.role, "", "a folder inside another is not taken for the Trash")
        XCTAssertEqual(boxes.first { $0.path == "5" }?.role, "trash")
        XCTAssertEqual(boxes.first { $0.path == "6" }?.role, "")
        // What the server says wins, and only one folder gets each part.
        let said = JMAPSession.boxes([["id": "1", "name": "Papierkorb", "role": "trash"], ["id": "2", "name": "Trash"], ["id": "3", "name": "Junk", "role": "spam"]], account: "a")
        XCTAssertEqual(said.map(\.role), ["trash", "", "junk"])
    }

    // MARK: Sending

    func testAMailIsSentThroughTheSameServerAndKeptInSent() async throws {
        let server = FakeJMAP()
        let store = mailStore()
        let session = try session(server, store)
        let id = session.account.id
        await session.sync()
        let raw = Data(letter("Going out", from: "Ana Reyes <ana@example.org>").replacingOccurrences(of: "\n", with: "\r\n").utf8)
        try await session.send(MailOutgoing(account: id, sender: "ana@example.org", recipients: ["tom@example.org", "hidden@example.org"], subject: "Going out", raw: raw, sendAt: Date()))
        XCTAssertEqual(server.sent.count, 1)
        XCTAssertEqual(server.sent.first?.from, "ana@example.org")
        XCTAssertEqual(server.sent.first?.to, ["tom@example.org", "hidden@example.org"], "everyone it goes to is named to the server, hidden ones too")
        let copy = try XCTUnwrap(server.all.first)
        XCTAssertEqual(copy.boxes, ["b2"])
        XCTAssertEqual(copy.keywords, ["$seen"])
        XCTAssertEqual(copy.raw, raw)
        await session.stop()
    }

    func testAMailTheServerWillNotSendLeavesNoCopyInSent() async throws {
        let server = FakeJMAP()
        let store = mailStore()
        let session = try session(server, store)
        await session.sync()
        let raw = Data(letter("Going nowhere").utf8)
        do {
            try await session.send(MailOutgoing(account: session.account.id, sender: "ana@example.org", recipients: ["who@nowhere.invalid"], subject: "x", raw: raw, sendAt: Date()))
            XCTFail("the server refused it")
        } catch let error as JMAPError {
            XCTAssertEqual(error.type, "invalidRecipients")
            XCTAssertTrue(error.message.contains("who@nowhere.invalid"))
        }
        XCTAssertEqual(server.sent.count, 0)
        XCTAssertEqual(server.all.count, 0, "a mail that was not sent does not sit in Sent as if it were")
        await session.stop()
    }

    func testAServerThatDoesNotSendSaysSo() async throws {
        let server = FakeJMAP()
        server.sends = false
        let store = mailStore()
        let session = try session(server, store)
        await session.sync()
        do {
            try await session.send(MailOutgoing(account: session.account.id, sender: "ana@example.org", recipients: ["tom@example.org"], subject: "x", raw: Data(letter("x").utf8), sendAt: Date()))
            XCTFail("this server cannot send")
        } catch {
            XCTAssertTrue(MailSession.words(error).contains("does not send mail"))
        }
        XCTAssertEqual(server.all.count, 0)
        let report = await JMAPSession.check(session.account, secret: MailSecret(password: server.password), link: server.web.link)
        XCTAssertTrue(report.ok, "the account can still be added, to read mail")
        XCTAssertEqual(report.steps.last?.words.contains("does not send mail"), true)
        await session.stop()
    }

    // MARK: Trying an account

    func testTryingAnAccountSaysWhichStepBroke() async throws {
        let server = FakeJMAP()
        let store = mailStore()
        let good = try session(server, store, typed: "http://192.168.1.20:8080").account
        var report = await JMAPSession.check(good, secret: MailSecret(password: server.password), link: server.web.link)
        XCTAssertTrue(report.ok)
        XCTAssertEqual(report.steps.first { $0.id == "in.signin" }?.words, "Signed in. The password crossed the line in the open.", "an open line is said plainly")

        report = await JMAPSession.check(good, secret: MailSecret(password: "nope"), link: server.web.link)
        XCTAssertFalse(report.ok)
        XCTAssertTrue(report.signInRefused)
        XCTAssertEqual(report.steps.first { $0.id == "in.reach" }?.state, .ok)

        server.web.unreachable = ["192.168.1.20:8080"]
        report = await JMAPSession.check(good, secret: MailSecret(password: server.password), link: server.web.link)
        XCTAssertFalse(report.signInRefused)
        XCTAssertEqual(report.steps.first { $0.id == "in.reach" }?.state, .failed)
        XCTAssertEqual(report.steps.first { $0.id == "in.signin" }?.state, .notTried)

        let secure = try session(server, store, typed: "https://mail.example.org").account
        server.web.unreachable = []
        report = await JMAPSession.check(secure, secret: MailSecret(password: server.password), link: server.web.link)
        XCTAssertEqual(report.steps.first { $0.id == "in.signin" }?.words, "Signed in")
    }

    // MARK: Small things

    func testFlagsAndKeywordsGoBothWays() {
        XCTAssertEqual(JMAPSession.keyword(for: "\\Seen"), "$seen")
        XCTAssertEqual(JMAPSession.keyword(for: "\\Flagged"), "$flagged")
        XCTAssertEqual(JMAPSession.keyword(for: "\\Answered"), "$answered")
        XCTAssertEqual(JMAPSession.keyword(for: "$Forwarded"), "$forwarded")
        XCTAssertNil(JMAPSession.keyword(for: "\\Deleted"), "a JMAP server has no word for it")
        XCTAssertNil(JMAPSession.keyword(for: "two words"))
        XCTAssertNil(JMAPSession.keyword(for: "bad/../path\"x"))
        XCTAssertEqual(JMAPSession.flags(of: ["keywords": ["$seen": true, "$flagged": true, "$draft": false, "work": true]]), ["\\Flagged", "\\Seen", "work"])
        XCTAssertEqual(JMAPSession.pointer("a/b~c"), "a~1b~0c")
        XCTAssertEqual(JMAPSession.date("2026-12-23T08:30:00Z"), JMAPSession.date("2026-12-23T08:30:00.000Z"))
        XCTAssertNotNil(JMAPSession.date("2026-12-23T16:30:00+08:00"))
    }

    func testAMailFromTheFutureIsNotBelieved() {
        let now = Date()
        let mail: JSONValue = ["id": "m1", "receivedAt": .string(JMAPSession.stamp(now.addingTimeInterval(86400 * 400))), "subject": "Line one\nline two",
                               "from": [["name": " Tom Baker ", "email": "tom@example.org"]], "to": [["email": "ana@example.org"], ["name": "No address"]],
                               "messageId": ["1@example.org"], "references": ["0@example.org", "00@example.org"], "size": -5,
                               "header:list-id:asRaw:all": [" <news.example.org>\r\n second line"]]
        let row = JMAPSession.incoming(mail, uid: 9, own: ["ana@example.org"], now: now)
        XCTAssertEqual(row.date, now)
        XCTAssertEqual(row.subject, "Line one line two")
        XCTAssertEqual(row.from, MailPerson(name: "Tom Baker", address: "tom@example.org"))
        XCTAssertEqual(row.to.map(\.address), ["ana@example.org"], "someone without an address is nobody")
        XCTAssertEqual(row.messageID, "1@example.org")
        XCTAssertEqual(row.references, ["0@example.org", "00@example.org"])
        XCTAssertEqual(row.size, 0)
        XCTAssertEqual(row.headers["list-id"], "<news.example.org> second line", "a header is found whatever name the server answers it under")
    }

    func testANumberNoIntCanHoldIsNoNumber() {
        XCTAssertEqual(JSONValue.number(42).intValue, 42)
        XCTAssertEqual(JSONValue.number(-7).intValue, -7)
        XCTAssertNil(JSONValue.number(1.5).intValue)
        XCTAssertNil(JSONValue.number(1e300).intValue, "this used to stop Kea")
        XCTAssertNil(JSONValue.number(-1e300).intValue)
        XCTAssertNil(JSONValue.number(.infinity).intValue)
        XCTAssertNil(JSONValue.number(.nan).intValue)
        XCTAssertNil(JSONValue.string("42").intValue)
    }

    func testEachMailGetsOneNumberThatStays() {
        let store = mailStore()
        let first = store.jmapNumbers(account: "a", [("m1", "b1"), ("m2", "b2")])
        XCTAssertEqual(first, ["m1": 1, "m2": 2])
        XCTAssertEqual(store.jmapNumbers(account: "a", [("m3", "b3"), ("m1", "b1-new")]), ["m3": 3, "m1": 1])
        XCTAssertEqual(store.jmapMail(account: "a", uid: 1)?.blob, "b1-new")
        XCTAssertEqual(store.jmapNumbers(account: "other", [("m1", "x")]), ["m1": 1], "each account counts for itself")
        store.jmapForget(account: "a", emails: ["m2"])
        XCTAssertNil(store.jmapMail(account: "a", uid: 2))
        XCTAssertEqual(store.jmapNumbers(account: "a", [("m4", "b4")]), ["m4": 4], "a number is not handed out twice while a later one is in use")
        // The newest mail goes, with something still waiting to be told to the server about it. Its number is
        // not given to the next mail, and what waited is gone: it cannot be done to the wrong mail.
        store.addPending(account: "a", mailbox: "INBOX", uid: 4, kind: "flag", argument: "+\\Seen")
        store.addPending(account: "a", mailbox: "INBOX", uid: 3, kind: "flag", argument: "+\\Seen")
        store.jmapForget(account: "a", emails: ["m4"])
        XCTAssertEqual(store.pending(account: "a").map(\.uid), [3])
        XCTAssertEqual(store.jmapNumbers(account: "a", [("m5", "b5")]), ["m5": 5], "a number is never handed out twice")
        store.jmapForget(account: "a", emails: ["m5", "m3", "m1"])
        XCTAssertEqual(store.jmapNumbers(account: "a", [("m6", "b6")]), ["m6": 6], "also when every mail is gone")
        XCTAssertNil(store.jmapState(account: "a", kind: "Email"), "the note of the next number is no state of the server")
        store.setJMAPState(account: "a", kind: "Email", "s9")
        XCTAssertEqual(store.jmapState(account: "a", kind: "Email"), "s9")
        store.forget(account: "a")
        XCTAssertNil(store.jmapState(account: "a", kind: "Email"))
        XCTAssertNil(store.jmapMail(account: "a", uid: 1), "forgetting an account forgets its numbers")
    }
}
