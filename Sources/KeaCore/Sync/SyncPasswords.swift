import Foundation

/// Passwords are the one thing no merge may lose: whatever a merge leaves out ends up in the item's old passwords.
extension VaultItem {
    /// When a password record was changed, as the item says itself.
    public static func changed(_ value: JSONValue) -> Date? { value["updated"]?.doubleValue.map(Date.init(timeIntervalSinceReferenceDate:)) }

    /// The last word on two changes of the same item. A password that did not win is kept as an old one.
    public static func keepingOld(_ merged: JSONValue, _ mine: JSONValue, _ theirs: JSONValue) -> JSONValue {
        guard var out = merged.objectValue, let now = SyncJSON.decode(VaultItem.self, merged),
              let a = SyncJSON.decode(VaultItem.self, mine), let b = SyncJSON.decode(VaultItem.self, theirs) else { return merged }
        out["history"] = SyncJSON.value(now.oldPasswords(with: [a, b]))
        return .object(out)
    }

    private func oldPasswords(with others: [VaultItem]) -> [OldPassword] {
        let lost = others.filter { !$0.password.isEmpty }.map { OldPassword(password: $0.password, changed: $0.updated) }
        var seen: Set<String> = [password]
        // Of two the same, the one with the earlier date: that is when it went.
        let all = (history + others.flatMap(\.history) + lost).sorted { ($0.changed, $0.password) < ($1.changed, $1.password) }
        return Array(all.filter { seen.insert($0.password).inserted }.reversed().prefix(10))
    }

    private static let texts: [WritableKeyPath<VaultItem, String> & Sendable] = [
        \.name, \.username, \.password, \.totp, \.cardholder, \.number, \.expiryMonth, \.expiryYear, \.code, \.givenName, \.familyName,
        \.organization, \.street, \.city, \.region, \.postcode, \.country, \.phone, \.email, \.displayName, \.userHandle, \.privateKey,
    ]

    /// The same sign-in, card or address, saved on two devices before they met. What was changed last goes first;
    /// what only the older one has (a two-factor key, notes, more sites) stays.
    public static func joined(_ a: VaultItem, _ b: VaultItem, id: String) -> VaultItem {
        let (newer, older) = a.updated > b.updated ? (a, b) : (b, a)
        var out = newer
        out.id = id
        for part in texts where out[keyPath: part].isEmpty { out[keyPath: part] = older[keyPath: part] }
        for site in older.sites where !out.sites.contains(site) { out.sites.append(site) }
        var notes = [newer.notes, older.notes].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if notes.count == 2, notes[0].contains(notes[1]) { notes.removeLast() }
        // Two different two-factor keys: the newer is used, the other is not thrown away.
        if !older.totp.isEmpty, older.totp != out.totp, !notes.contains(where: { $0.contains(older.totp) }) { notes.append("Earlier two-factor key: " + older.totp) }
        out.notes = notes.joined(separator: "\n\n")
        out.favourite = newer.favourite || older.favourite
        out.created = min(newer.created, older.created)
        out.history = out.oldPasswords(with: [newer, older])
        return out
    }
}
