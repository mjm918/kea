import Network
import Security
import XCTest
@testable import KeaCore

/// The certificate rules, tried against an encrypted server on this Mac with a certificate that
/// nobody signed. The certificate is made fresh for each run with the system's `openssl` and only
/// lives in memory. Skipped when that tool is not there.
final class NetTLSLoopbackTests: XCTestCase {
    func testSelfSignedCertificateOnThisMacIsRefusedByDefault() async throws {
        let server = try await NetTLSTestServer.start()
        defer { server.stop() }
        do {
            let link = try await NetMailLink.open(host: "127.0.0.1", port: server.port, security: .tls, connectTimeout: 5)
            link.close()
            XCTFail("a certificate nobody signed must be refused, also on this Mac")
        } catch {
            let words = (error as? MailLinkError)?.message ?? "\(error)"
            XCTAssertTrue(words.contains("certificate"), words)
        }
    }

    func testTestSwitchAcceptsItAndTheLineWorksBothWays() async throws {
        let server = try await NetTLSTestServer.start()
        defer { server.stop() }
        let link = try await NetMailLink.open(host: "127.0.0.1", port: server.port, security: .tls, connectTimeout: 5,
                                              readTimeout: 5, acceptAnyCertificateForTests: true)
        defer { link.close() }
        XCTAssertTrue(link.isEncrypted)
        let reader = MailReader(link)
        let greeting = try await reader.line()
        XCTAssertEqual(String(decoding: greeting, as: UTF8.self), "* OK encrypted test server")
        try await link.write(Data("a1 NOOP\r\n".utf8))
        let echo = try await reader.line()
        XCTAssertEqual(String(decoding: echo, as: UTF8.self), "ECHO a1 NOOP")
        let again = await { do { try await link.startTLS(); return "" } catch { return (error as? MailLinkError)?.message ?? "?" } }()
        XCTAssertEqual(again, "The line to 127.0.0.1 is already encrypted.")
    }
}

/// An encrypted echo server on 127.0.0.1 with a throw-away certificate.
final class NetTLSTestServer: @unchecked Sendable {
    let port: Int
    private let listener: NWListener

    private init(listener: NWListener, port: Int) {
        self.listener = listener
        self.port = port
    }

    func stop() { listener.cancel() }

    static func start() async throws -> NetTLSTestServer {
        let identity = try makeIdentity()
        let tls = NWProtocolTLS.Options()
        guard let wrapped = sec_identity_create(identity) else { throw XCTSkip("could not use the test certificate") }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, wrapped)
        let parameters = NWParameters(tls: tls)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "net.tls.test.server")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.send(content: Data("* OK encrypted test server\r\n".utf8), completion: .contentProcessed { _ in })
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { data, _, _, _ in
                guard let data else { return }
                connection.send(content: Data("ECHO ".utf8) + data, completion: .contentProcessed { _ in })
            }
        }
        let once = NetTestFlag()
        let port: Int = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard !once.isSet else { return }
                    once.set()
                    continuation.resume(returning: Int(listener.port?.rawValue ?? 0))
                case .failed(let error):
                    guard !once.isSet else { return }
                    once.set()
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        return NetTLSTestServer(listener: listener, port: port)
    }

    /// Makes a key and a certificate nobody signed, and loads them without touching the keychain.
    private static func makeIdentity() throws -> SecIdentity {
        let tool = "/usr/bin/openssl"
        guard FileManager.default.isExecutableFile(atPath: tool) else { throw XCTSkip("no openssl on this machine") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mailnet-tls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = folder.appendingPathComponent("key.pem").path
        let certificate = folder.appendingPathComponent("cert.pem").path
        let bundle = folder.appendingPathComponent("bundle.p12").path
        let word = UUID().uuidString   // only guards the file for the second it exists
        try run(tool, ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", certificate,
                       "-days", "2", "-subj", "/CN=localhost"])
        try run(tool, ["pkcs12", "-export", "-inkey", key, "-in", certificate, "-out", bundle, "-passout", "pass:\(word)"])
        let data = try Data(contentsOf: URL(fileURLWithPath: bundle))
        var items: CFArray?
        let options: [String: Any] = [kSecImportExportPassphrase as String: word, kSecImportToMemoryOnly as String: true]
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first,
              let found = first[kSecImportItemIdentity as String] else {
            throw XCTSkip("could not load the test certificate (status \(status))")
        }
        return found as! SecIdentity
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw XCTSkip("openssl could not make a test certificate") }
    }
}
