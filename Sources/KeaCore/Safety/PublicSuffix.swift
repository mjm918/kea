import Foundation

/// Which part of a host name one owner controls, by the Public Suffix List: "github.com" for "gist.github.com",
/// "bbc.co.uk" for "www.bbc.co.uk", but "alice.github.io" for "alice.github.io", as github.io is shared by many owners.
public enum PublicSuffix {
    private struct Rules: Sendable {
        var plain: Set<String> = []
        /// "*.ck" kept as "ck".
        var wildcard: Set<String> = []
        /// "!www.ck" kept as "www.ck".
        var exception: Set<String> = []
    }

    private static let rules: Rules = {
        var out = Rules()
        for line in PublicSuffixData.rules.split(separator: "\n") {
            if line.hasPrefix("!") { out.exception.insert(String(line.dropFirst())) }
            else if line.hasPrefix("*.") { out.wildcard.insert(String(line.dropFirst(2))) }
            else { out.plain.insert(String(line)) }
        }
        return out
    }()

    /// The public suffix of a host: "co.uk", "github.io", "com". Nil for addresses and single names.
    public static func suffix(of host: String) -> String? {
        let labels = labels(of: host)
        guard labels.count > 1 || (labels.count == 1 && !isAddress(host)) else { return nil }
        let rules = Self.rules
        for i in labels.indices {
            let candidate = labels[i...].joined(separator: ".")
            if rules.exception.contains(candidate) { return labels[(i + 1)...].joined(separator: ".") }
            if rules.plain.contains(candidate) { return candidate }
            if i + 1 < labels.count, rules.wildcard.contains(labels[(i + 1)...].joined(separator: ".")) { return candidate }
        }
        // No rule: the last label is the suffix.
        return labels.last
    }

    /// The name one owner controls: the public suffix and one label more. A host that is itself a public suffix,
    /// a single name such as "localhost", or an IP address comes back as it is.
    public static func registrableDomain(of host: String) -> String {
        let clean = labels(of: host).joined(separator: ".")
        guard !isAddress(host), clean.contains("."), let suffix = suffix(of: clean), clean != suffix else { return clean }
        let own = clean.dropLast(suffix.count + 1)
        let last = own.split(separator: ".").last.map(String.init) ?? String(own)
        return last + "." + suffix
    }

    /// Two hosts belong to the same owner.
    public static func sameSite(_ a: String, _ b: String) -> Bool {
        registrableDomain(of: a) == registrableDomain(of: b)
    }

    private static func labels(of host: String) -> [String] {
        var name = host.lowercased()
        while name.hasSuffix(".") { name.removeLast() }
        return name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    }

    private static func isAddress(_ host: String) -> Bool {
        host.contains(":") || host.split(separator: ".").allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }
}
