import CryptoKit
import Foundation
import Security

/// A server's certificate that the Mac does not know, shown to the person so they can decide.
public struct MailCertificate: Equatable, Sendable {
    public var host: String
    public var port: Int
    /// Who the certificate says it is for.
    public var name: String
    /// The last day it is good.
    public var until: Date?
    /// The SHA-256 of the certificate, in hex. This is what a "trust this one" is tied to.
    public var fingerprint: String
    /// Why the Mac does not take it, in plain words.
    public var why: String
    /// The person trusted another certificate for this server before, and this is not it.
    public var changed: Bool

    public init(host: String, port: Int, name: String, until: Date?, fingerprint: String, why: String, changed: Bool = false) {
        self.host = host
        self.port = port
        self.name = name
        self.until = until
        self.fingerprint = fingerprint
        self.why = why
        self.changed = changed
    }

    public var key: String { MailTrust.key(host: host, port: port) }

    /// The fingerprint the way people compare it: pairs with colons, the middle left out.
    public var shortFingerprint: String {
        let pairs = stride(from: 0, to: fingerprint.count, by: 2).map { i -> String in
            let start = fingerprint.index(fingerprint.startIndex, offsetBy: i)
            return String(fingerprint[start..<fingerprint.index(start, offsetBy: min(2, fingerprint.count - i))]).uppercased()
        }
        guard pairs.count > 8 else { return pairs.joined(separator: ":") }
        return pairs.prefix(4).joined(separator: ":") + " … " + pairs.suffix(4).joined(separator: ":")
    }

    public var longFingerprint: String {
        stride(from: 0, to: fingerprint.count, by: 2).map { i -> String in
            let start = fingerprint.index(fingerprint.startIndex, offsetBy: i)
            return String(fingerprint[start..<fingerprint.index(start, offsetBy: min(2, fingerprint.count - i))]).uppercased()
        }.joined(separator: ":")
    }
}

/// The certificates a person chose to trust, by server. A server with an entry here is let through only
/// with that exact certificate (or with one the Mac trusts by itself). Nothing here turns checking off.
public final class MailTrust: @unchecked Sendable {
    public static let shared = MailTrust()
    private let lock = NSLock()
    private var pins: [String: String] = [:]
    private var refused: [String: MailCertificate] = [:]

    public static func key(host: String, port: Int) -> String { "\(host.lowercased()):\(port)" }

    /// Replaces every pin: called with what the saved accounts hold.
    public func setPins(_ all: [String: String]) {
        lock.withLock { pins = all.mapValues { $0.lowercased() } }
    }

    /// One more pin, for an account that is still being set up.
    public func add(_ fingerprint: String, for key: String) {
        lock.withLock { pins[key.lowercased()] = fingerprint.lowercased() }
    }

    public func pin(host: String, port: Int) -> String? {
        lock.withLock { pins[Self.key(host: host, port: port)] }
    }

    func noteRefused(_ certificate: MailCertificate) {
        lock.withLock { refused[certificate.key] = certificate }
    }

    /// The certificate that stopped the last line to this server, if one did. Asking takes it away.
    public func takeRefused(host: String, port: Int) -> MailCertificate? {
        lock.withLock { refused.removeValue(forKey: Self.key(host: host, port: port)) }
    }

    // MARK: Reading a certificate

    public static func fingerprint(of certificate: SecCertificate) -> String {
        SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02x", $0) }.joined()
    }

    /// Decides one server's certificate. True: let the line through. False: stop, and keep what was shown.
    /// - A certificate the person pinned for this server passes, and only that exact one.
    /// - Otherwise the Mac's own check decides.
    static func judge(_ trust: SecTrust, host: String, port: Int) -> (pass: Bool, pinned: Bool, shown: MailCertificate?) {
        let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
        let print = leaf.map(fingerprint(of:))
        let pinned = shared.pin(host: host, port: port)
        if let print, let pinned, pinned == print { return (true, true, nil) }
        var error: CFError?
        if SecTrustEvaluateWithError(trust, &error) { return (true, false, nil) }
        guard let leaf, let print else { return (false, false, nil) }
        let shown = MailCertificate(host: host, port: port, name: (SecCertificateCopySubjectSummary(leaf) as String?) ?? host,
                                    until: SecCertificateCopyNotValidAfterDate(leaf) as Date?, fingerprint: print,
                                    why: why(error), changed: pinned != nil)
        return (false, false, shown)
    }

    private static func why(_ error: CFError?) -> String {
        guard let error else { return "The Mac could not check it." }
        switch CFErrorGetCode(error) {
        case Int(errSecCertificateExpired): return "It is out of date."
        case Int(errSecCertificateNotValidYet): return "It is not valid yet."
        case Int(errSecHostNameMismatch): return "It was made for another server name."
        case Int(errSecNotTrusted), Int(errSecCreateChainFailed), Int(errSecMissingRequiredExtension):
            return "It was not signed by anyone the Mac trusts. Small mail hosts often sign their own."
        case Int(errSecCertificateRevoked): return "It was taken back by whoever made it."
        default: return (CFErrorCopyDescription(error) as String?) ?? "The Mac does not trust it."
        }
    }
}
