import Foundation

/// What the user's own mail provider found out about the sender.
public enum MailSenderVerdict: Equatable, Sendable {
    /// The provider checked that the mail really comes from this domain.
    case checked(String)
    /// The provider's check failed. The text says why, in a few plain words.
    case failed(String)
    /// The provider said nothing we can trust.
    case unknown
}

/// A sign that a mail may not be what it looks like. None of these is proof.
public enum MailWarning: Equatable, Sendable {
    /// The shown name is a mail address on another domain than the real one.
    case nameShowsOtherAddress(shown: String)
    /// Replies would go to another domain.
    case replyToElsewhere(domain: String)
    /// The sender's domain looks like one the user writes to, but is not it.
    case lookalike(of: String)
    /// A link shows one site as its text while it goes to another.
    case linkGoesElsewhere(shown: String, real: String)
}

/// The sender check of one mail: the provider's verdict and the warning signs.
public struct MailSenderCheck: Equatable, Sendable {
    public var verdict: MailSenderVerdict
    public var warnings: [MailWarning]

    public init(verdict: MailSenderVerdict, warnings: [MailWarning]) {
        self.verdict = verdict
        self.warnings = warnings
    }

    /// Checks who a mail is really from.
    ///
    /// Only the user's own provider is believed: the topmost Authentication-Results header whose server name
    /// is one of `trustedServers` or ends with "." plus one of them (for Gmail pass "google.com"). A header with
    /// another server name, or with none, is ignored, because the sender can write those.
    ///
    /// - `trustedServers`: server names of the user's own mail provider.
    /// - `knownDomains`: domains the user writes to, for the lookalike test.
    public static func check(_ facts: MailFacts, trustedServers: [String], knownDomains: [String] = []) -> MailSenderCheck {
        MailSenderCheck(verdict: verdict(facts, trustedServers: trustedServers),
                        warnings: warnings(facts, knownDomains: knownDomains))
    }

    // MARK: Authentication-Results

    struct Results {
        var server: String
        var lines: [(method: String, result: String, props: [String: String])]

        func first(_ method: String) -> (method: String, result: String, props: [String: String])? {
            lines.first { $0.method == method }
        }
    }

    private static let methodPattern = MailPattern(#"^\s*([a-z0-9\-]+)(?:/[0-9]+)?\s*=\s*([a-z]+)"#)
    private static let propPattern = MailPattern(#"(?<![a-z0-9.\-])([a-z0-9\-]++\.[a-z0-9_\-]++)\s?=\s?(?:"([^"]*)"|([^\s;]+))"#)

    /// Reads one Authentication-Results value (RFC 8601). Nil when it has no server name.
    static func parse(_ value: String) -> Results? {
        let parts = split(MailText.squash(uncomment(String(value.prefix(8_000)))))
        guard let head = parts.first else { return nil }
        let name = head.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        // The first part must be a server name, not a result like "spf=pass".
        guard !name.isEmpty, !name.contains("="), name.contains(".") else { return nil }
        var results = Results(server: name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")), lines: [])
        for part in parts.dropFirst() {
            guard let method = methodPattern.first(in: part) else { continue }
            var props: [String: String] = [:]
            for prop in propPattern.all(in: (part as NSString).mailCut(method.end, (part as NSString).length)) {
                let key = prop[1].lowercased()
                if props[key] == nil { props[key] = (prop.range(2) != nil ? prop[2] : prop[3]).lowercased() }
            }
            results.lines.append((method[1].lowercased(), method[2].lowercased(), props))
        }
        return results
    }

    /// The server name a line starts with, in small letters. Empty when the line starts with something else.
    private static func serverName(_ value: String) -> String {
        let head = uncomment(String(value.prefix(600))).split(separator: ";", omittingEmptySubsequences: false).first ?? ""
        let name = head.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        guard !name.contains("="), name.contains(".") else { return "" }
        return name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    /// Takes "(comments)" out of a header value. Comments can nest.
    private static func uncomment(_ value: String) -> String {
        var out = ""
        var depth = 0
        var quoted = false
        var escaped = false
        for character in value {
            if escaped {
                escaped = false
                if depth == 0 { out.append(character) }
                continue
            }
            if character == "\\" {
                escaped = true
                if depth == 0 { out.append(character) }
            } else if character == "\"", depth == 0 {
                quoted.toggle()
                out.append(character)
            } else if character == "(", !quoted {
                depth += 1
            } else if character == ")", !quoted, depth > 0 {
                depth -= 1
                out.append(" ")
            } else if depth == 0 {
                out.append(character)
            }
        }
        return out
    }

    /// Cuts a header value at each ";" that is not inside quotes.
    private static func split(_ value: String) -> [String] {
        var parts: [String] = [""]
        var quoted = false
        for character in value {
            if character == "\"" { quoted.toggle() }
            if character == ";", !quoted {
                parts.append("")
            } else {
                parts[parts.count - 1].append(character)
            }
        }
        return parts
    }

    /// The domain of a value like "bounce@mail.shop.example", "@shop.example" or "shop.example".
    private static func domain(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "" }
        let tail = value.lastIndex(of: "@").map { String(value[value.index(after: $0)...]) } ?? value
        return tail.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " <>."))
    }

    static func verdict(_ facts: MailFacts, trustedServers: [String]) -> MailSenderVerdict {
        let from = facts.from.domain
        let trusted = trustedServers.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .")) }.filter { !$0.isEmpty }
        guard !from.isEmpty, !trusted.isEmpty else { return .unknown }
        var found: Results?
        for value in facts.all("Authentication-Results") {
            // Look at the server name first, so lines from other servers are never read any further.
            let server = serverName(value)
            guard trusted.contains(where: { server == $0 || server.hasSuffix("." + $0) }) else { continue }
            found = parse(value)
            break
        }
        guard let results = found else { return .unknown }

        func aligned(_ other: String) -> Bool { MailDomains.related(other, from) }
        let dkims = results.lines.filter { $0.method == "dkim" }
        let spf = results.first("spf")

        if let dmarc = results.first("dmarc") {
            if dmarc.result == "pass" {
                // The provider names the From domain it checked. It must be ours, or the header is not about this From.
                let named = domain(dmarc.props["header.from"])
                return named.isEmpty || aligned(named) ? .checked(from) : .unknown
            }
            if dmarc.result == "fail" { return .failed("DMARC check failed for \(from)") }
        }
        // No DMARC answer: a signature or a sending server that belongs to the From domain is as good.
        if dkims.contains(where: { $0.result == "pass" && aligned(domain($0.props["header.d"] ?? $0.props["header.i"])) }) {
            return .checked(from)
        }
        if let spf, spf.result == "pass", aligned(domain(spf.props["smtp.mailfrom"])) {
            return .checked(from)
        }
        if let spf, spf.result == "fail" {
            return .failed("SPF failed: the sending server may not send for \(from)")
        }
        if !dkims.isEmpty, dkims.allSatisfy({ $0.result == "fail" }), let spf, spf.result == "softfail" {
            return .failed("DKIM and SPF checks failed for \(from)")
        }
        return .unknown
    }

    // MARK: Warning signs

    static func warnings(_ facts: MailFacts, knownDomains: [String]) -> [MailWarning] {
        var found: [MailWarning] = []
        let from = facts.from.domain

        // 1. "billing@bank.example" <someone@other.example>
        if let shown = MailText.mailbox.first(in: facts.from.name)?[0] {
            let shownDomain = domain(shown)
            if !from.isEmpty, shown.lowercased() != facts.from.address.lowercased(), !MailDomains.related(shownDomain, from) {
                found.append(.nameShowsOtherAddress(shown: shown.lowercased()))
            }
        }

        // 2. Reply-To on another domain.
        if let reply = facts.header("Reply-To"), let address = MailText.mailbox.first(in: reply)?[0] {
            let replyDomain = domain(address)
            if !from.isEmpty, !replyDomain.isEmpty, !MailDomains.related(replyDomain, from) {
                found.append(.replyToElsewhere(domain: replyDomain))
            }
        }

        // 3. A domain that looks like one the user writes to.
        if !from.isEmpty {
            let label = MailDomains.mainLabel(from)
            for known in knownDomains.map({ $0.lowercased() }) where !known.isEmpty && !MailDomains.related(known, from) {
                let other = MailDomains.mainLabel(known)
                guard other != label, other.count >= 4 else { continue }
                if skeleton(label) == skeleton(other) || (other.count >= 6 && oneEditApart(label, other)) {
                    found.append(.lookalike(of: known))
                    break
                }
            }
        }

        // 4. A link that shows one site and goes to another.
        var seen = Set<String>()
        for anchor in MailMarkup.anchors(in: facts.html).anchors where found.count < 8 {
            guard !anchor.label.contains(" "), let shown = MailDomains.host(of: anchor.label), !anchor.label.contains("@"),
                  let address = MailHTML.remote(anchor.href), let real = URL(string: address)?.host?.lowercased() else { continue }
            let bare = shown.hasPrefix("www.") ? String(shown.dropFirst(4)) : shown
            let realBare = real.hasPrefix("www.") ? String(real.dropFirst(4)) : real
            if !MailDomains.related(bare, realBare), seen.insert(bare + ">" + realBare).inserted {
                found.append(.linkGoesElsewhere(shown: bare, real: realBare))
            }
        }
        return found
    }

    /// Letters that pass for each other, in the Latin letter most often meant.
    private static let confusables: [Character: Character] = [
        "0": "o", "1": "l", "i": "l", "|": "l", "5": "s", "3": "e", "8": "b", "q": "g",
        "а": "a", "е": "e", "о": "o", "р": "p", "с": "c", "х": "x", "у": "y", "і": "l", "ѕ": "s", "ԁ": "d", "ј": "j", "һ": "h", "к": "k", "м": "m", "т": "t", "в": "b", "н": "h",
        "ο": "o", "α": "a", "ν": "v", "ι": "l", "κ": "k", "ρ": "p", "τ": "t", "υ": "u", "ε": "e",
        "é": "e", "è": "e", "ê": "e", "ë": "e", "á": "a", "à": "a", "â": "a", "ä": "a", "ó": "o", "ò": "o", "ö": "o", "ô": "o",
        "ú": "u", "ù": "u", "ü": "u", "í": "l", "ì": "l", "ï": "l", "ı": "l", "ł": "l", "ç": "c", "ñ": "n",
    ]

    /// A name with look-alike letters folded together, so "fernhi11" and "fernhill" read the same.
    static func skeleton(_ label: String) -> String {
        var out = ""
        for character in label.lowercased() where character != "-" {
            out.append(confusables[character] ?? character)
        }
        return out.replacingOccurrences(of: "rn", with: "m").replacingOccurrences(of: "vv", with: "w")
            .replacingOccurrences(of: "cl", with: "d")
    }

    /// True when one letter was added, dropped, changed or swapped with its neighbour.
    static func oneEditApart(_ a: String, _ b: String) -> Bool {
        let first = Array(a), second = Array(b)
        guard first != second, abs(first.count - second.count) <= 1 else { return false }
        var start = 0
        while start < first.count, start < second.count, first[start] == second[start] { start += 1 }
        var endA = first.count, endB = second.count
        while endA > start, endB > start, first[endA - 1] == second[endB - 1] {
            endA -= 1
            endB -= 1
        }
        let restA = Array(first[start..<endA]), restB = Array(second[start..<endB])
        if restA.count <= 1, restB.count <= 1 { return true }
        return restA.count == 2 && restB.count == 2 && restA[0] == restB[1] && restA[1] == restB[0]
    }
}
