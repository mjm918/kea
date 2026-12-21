import CryptoKit
import Foundation

// MARK: What another password manager hands over

/// One entry another password manager hands to Kea through the Mac's "export to another app" (Apple Passwords,
/// 1Password, Bitwarden…), in plain values, so this file needs nothing from Apple's sign-in framework.
public struct ExchangedEntry: Sendable, Equatable {
    public var title: String
    /// The pages it belongs to, as the other app wrote them.
    public var urls: [String]
    public var created: Date?
    public var modified: Date?
    public var favourite: Bool
    public var parts: [Part]

    public enum Part: Sendable, Equatable {
        case password(username: String, password: String)
        /// `key` is the private key as the exchange format carries it: PKCS#8.
        case passkey(site: String, username: String, displayName: String, credentialID: Data, userHandle: Data, key: Data)
        case code(secret: Data, digits: Int, period: Int, algorithm: String)
        case note(String)
        /// `expiry` is "2029-04", the exchange format's year and month.
        case card(holder: String, number: String, expiry: String, code: String)
        case address(street: String, city: String, region: String, postcode: String, country: String, phone: String)
        /// Something Kea has no place for, by a plain name in the plural: "Wi-Fi passwords".
        case other(String)
    }

    public init(title: String, urls: [String] = [], created: Date? = nil, modified: Date? = nil, favourite: Bool = false, parts: [Part]) {
        self.title = title
        self.urls = urls
        self.created = created
        self.modified = modified
        self.favourite = favourite
        self.parts = parts
    }
}

public enum CredentialExchange {
    /// What a hand-over changed in the vault.
    public struct Result: Sendable, Equatable {
        /// New sign-ins.
        public var logins = 0
        /// Sign-ins Kea had, whose password was older.
        public var updated = 0
        public var passkeys = 0
        public var codes = 0
        public var cards = 0
        public var addresses = 0
        public var notes = 0
        /// Already in Kea, left as they were.
        public var same = 0
        /// What Kea could not keep, by plain name.
        public var skipped: [String: Int] = [:]

        public init() {}

        public var kept: Int { logins + updated + passkeys + cards + addresses + notes }

        /// "212 passwords, 14 passkeys and 9 two-factor codes".
        public var keptText: String {
            let parts = [Self.count(logins, "password"), Self.count(updated, "newer password"), Self.count(passkeys, "passkey"),
                         Self.count(codes, "two-factor code"), Self.count(cards, "card"),
                         Self.count(addresses, "address", plural: "addresses"), Self.count(notes, "note")].compactMap { $0 }
            return Self.list(parts)
        }

        /// The lines under the headline: what was there already, and what was left out.
        public var detail: String {
            var lines: [String] = []
            if same > 0 { lines.append(same == 1 ? "1 item was in Kea already." : "\(same) items were in Kea already.") }
            let left = skipped.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value))" }
            if !left.isEmpty { lines.append("Kea has no place for these yet, so they stay where they were: \(Self.list(left)).") }
            return lines.joined(separator: "\n")
        }

        private static func count(_ n: Int, _ word: String, plural: String? = nil) -> String? {
            n == 0 ? nil : n == 1 ? "1 \(word)" : "\(n) \(plural ?? word + "s")"
        }

        private static func list(_ parts: [String]) -> String {
            guard parts.count > 1 else { return parts.first ?? "" }
            return parts.dropLast().joined(separator: ", ") + " and " + (parts.last ?? "")
        }
    }

    /// The name Kea files a page under: its host, without "www.".
    public static func site(of url: String) -> String? {
        let text = url.contains("://") ? url : "https://" + url
        guard let host = URL(string: text)?.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The passkey's key the way the vault keeps it (the P-256 number alone, base64), from what the exchange
    /// format carries (PKCS#8). Nil for a key of another kind: Kea signs with P-256 only.
    public static func vaultKey(from key: Data) -> String? {
        let made = (try? P256.Signing.PrivateKey(derRepresentation: key))
            ?? (try? P256.Signing.PrivateKey(rawRepresentation: key))
            ?? (try? P256.Signing.PrivateKey(x963Representation: key))
        return made?.rawRepresentation.base64EncodedString()
    }

    /// A two-factor secret the way a login keeps it: plain base32 for the usual kind (6 digits, 30 seconds, SHA1),
    /// an otpauth link for the rest.
    public static func codeText(secret: Data, digits: Int, period: Int, algorithm: String, name: String) -> String {
        let text = TOTP.base32(from: secret)
        let kind = algorithm.uppercased().replacingOccurrences(of: "-", with: "")
        if digits == 6, period == 30, kind == "SHA1" { return text }
        var link = URLComponents()
        link.scheme = "otpauth"
        link.host = "totp"
        link.path = "/" + name
        link.queryItems = [URLQueryItem(name: "secret", value: text), URLQueryItem(name: "digits", value: String(digits)),
                           URLQueryItem(name: "period", value: String(period)), URLQueryItem(name: "algorithm", value: kind)]
        return link.string ?? text
    }

    /// Puts handed-over entries into the vault's items. Nothing Kea has is thrown away: a password that loses
    /// to a newer one stays in that sign-in's history.
    public static func merge(_ entries: [ExchangedEntry], into items: inout [VaultItem], now: Date = Date()) -> Result {
        var result = Result()
        for entry in entries { merge(entry, into: &items, result: &result, now: now) }
        return result
    }

    private static func merge(_ entry: ExchangedEntry, into items: inout [VaultItem], result: inout Result, now: Date) {
        var sites: [String] = []
        for site in entry.urls.compactMap(site(of:)) where !sites.contains(site) { sites.append(site) }
        let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var notes = entry.parts.compactMap { part -> String? in
            if case .note(let text) = part { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
            return nil
        }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        var code = ""
        for part in entry.parts {
            if case .code(let secret, let digits, let period, let algorithm) = part, code.isEmpty, !secret.isEmpty {
                code = codeText(secret: secret, digits: digits, period: period, algorithm: algorithm, name: sites.first ?? title)
            }
        }

        // Sign-ins. A code with no password still needs a sign-in to live on.
        var passwords: [(username: String, password: String)] = entry.parts.compactMap { part in
            if case .password(let username, let password) = part, !(username.isEmpty && password.isEmpty) { return (username, password) }
            return nil
        }
        if passwords.isEmpty, !code.isEmpty { passwords = [(entry.parts.passkeyName ?? "", "")] }
        for (n, login) in passwords.enumerated() {
            let extra = n == 0 ? (notes: notes, code: code) : (notes: "", code: "")
            // The same account on the same owner's sites is one sign-in: "accounts.google.com" and "google.com".
            let owners = Set(sites.map(PublicSuffix.registrableDomain(of:)))
            let match = items.firstIndex { item in
                guard item.kind == .login, item.username == login.username else { return false }
                if sites.isEmpty { return item.sites.isEmpty && item.name == title }
                return !owners.isDisjoint(with: item.sites.map(PublicSuffix.registrableDomain(of:)))
            }
            if let i = match {
                var changed = false
                if !login.password.isEmpty, items[i].password != login.password {
                    if let theirs = entry.modified, theirs < items[i].updated, !items[i].password.isEmpty {
                        // Kea's is newer: keep it, and keep theirs where it can be found.
                        if !items[i].history.contains(where: { $0.password == login.password }) {
                            items[i].history = Array((items[i].history + [.init(password: login.password, changed: theirs)]).prefix(10))
                        }
                    } else {
                        items[i].setPassword(login.password, at: now)
                        result.updated += 1
                        changed = true
                    }
                }
                for site in sites where !items[i].sites.contains(site) { items[i].sites.append(site) }
                if items[i].totp.isEmpty, !extra.code.isEmpty { items[i].totp = extra.code; result.codes += 1; changed = true }
                if items[i].notes.isEmpty, !extra.notes.isEmpty { items[i].notes = extra.notes }
                if !changed { result.same += 1 }
            } else {
                var item = VaultItem(kind: .login, name: sites.first ?? (title.isEmpty ? "Sign-in" : title))
                item.sites = sites
                item.username = login.username
                item.password = login.password
                item.totp = extra.code
                item.notes = extra.notes
                item.favourite = entry.favourite
                item.created = entry.created ?? now
                item.updated = entry.modified ?? now
                items.append(item)
                result.logins += 1
                if !extra.code.isEmpty { result.codes += 1 }
            }
        }
        if !passwords.isEmpty { notes = "" }

        for part in entry.parts {
            switch part {
            case .password, .code, .note:
                break
            case .passkey(let site, let username, let displayName, let credentialID, let userHandle, let key):
                let id = Passkey.base64url(credentialID)
                if items.contains(where: { $0.kind == .passkey && $0.credentialID == id }) { result.same += 1; continue }
                guard !site.isEmpty, !credentialID.isEmpty, let kept = vaultKey(from: key) else {
                    result.skipped["passkeys of a kind Kea can’t sign with", default: 0] += 1
                    continue
                }
                var item = VaultItem(kind: .passkey, name: site)
                item.sites = [site.lowercased()]
                item.username = username
                item.displayName = displayName
                item.credentialID = id
                item.userHandle = Passkey.base64url(userHandle)
                item.privateKey = kept
                item.notes = notes
                item.favourite = entry.favourite
                item.created = entry.created ?? now
                item.updated = entry.modified ?? now
                items.append(item)
                notes = ""
                result.passkeys += 1
            case .card(let holder, let number, let expiry, let code):
                let digits = number.filter(\.isNumber)
                guard !digits.isEmpty else { continue }
                if items.contains(where: { $0.kind == .card && $0.number.filter(\.isNumber) == digits }) { result.same += 1; continue }
                var item = VaultItem(kind: .card, name: title.isEmpty ? "Card" : title)
                item.cardholder = holder
                item.number = number
                (item.expiryYear, item.expiryMonth) = yearAndMonth(expiry)
                item.code = code
                item.notes = notes
                item.favourite = entry.favourite
                item.created = entry.created ?? now
                item.updated = entry.modified ?? now
                items.append(item)
                notes = ""
                result.cards += 1
            case .address(let street, let city, let region, let postcode, let country, let phone):
                guard !(street.isEmpty && city.isEmpty && postcode.isEmpty) else { continue }
                var item = VaultItem(kind: .address, name: title.isEmpty ? "Address" : title)
                item.street = street
                item.city = city
                item.region = region
                item.postcode = postcode
                item.country = country
                item.phone = phone
                let key = { (a: VaultItem) in plain(a.streetLines.first ?? "") + "|" + plain(a.postcode) }
                if items.contains(where: { $0.kind == .address && key($0) == key(item) }) { result.same += 1; continue }
                item.notes = notes
                item.favourite = entry.favourite
                item.created = entry.created ?? now
                item.updated = entry.modified ?? now
                items.append(item)
                notes = ""
                result.addresses += 1
            case .other(let name):
                result.skipped[name, default: 0] += 1
            }
        }

        // A note that came with nothing to hang on is a note of its own.
        if !notes.isEmpty {
            let name = title.isEmpty ? "Note" : title
            if items.contains(where: { $0.kind == .note && $0.name == name && $0.notes == notes }) { result.same += 1; return }
            var item = VaultItem(kind: .note, name: name)
            item.notes = notes
            item.sites = sites
            item.favourite = entry.favourite
            item.created = entry.created ?? now
            item.updated = entry.modified ?? now
            items.append(item)
            result.notes += 1
        }
    }

    /// "2029-04" (and "04/29", which some apps write) as year and month.
    static func yearAndMonth(_ text: String) -> (year: String, month: String) {
        let parts = text.split(whereSeparator: { !$0.isNumber }).map(String.init)
        guard parts.count >= 2 else { return ("", "") }
        let yearFirst = parts[0].count == 4
        let year = yearFirst ? parts[0] : parts[1]
        let month = yearFirst ? parts[1] : parts[0]
        guard let m = Int(month), (1...12).contains(m) else { return ("", "") }
        return (year.count == 2 ? "20" + year : year, m < 10 ? "0\(m)" : "\(m)")
    }

    private static func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
}

private extension Array where Element == ExchangedEntry.Part {
    /// The account name of the entry's passkey, when it has one.
    var passkeyName: String? {
        for part in self { if case .passkey(_, let username, _, _, _, _) = part { return username } }
        return nil
    }
}
