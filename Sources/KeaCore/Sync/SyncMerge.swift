import Foundation

/// How two changes to the same thing become one. With what both sides started from, a change on one side only is
/// always kept; the rule says what happens when both sides changed it.
public indirect enum SyncRule: Sendable {
    /// The newer change wins.
    case newest
    /// An object: each field on its own, with a rule of its own or `newest`.
    case fields([String: SyncRule])
    /// A list of texts in no special order: what either side added is added, what either side removed is removed.
    case set
    /// A list of objects with an id. `same` names a field that also tells two of them are the same thing
    /// (an address), for lists that were made apart.
    case list(id: String, same: String?, each: SyncRule)
    /// An object used as a dictionary: each key on its own.
    case map(SyncRule)
}

public enum SyncMerge {
    /// `base` is what both sides had before; nil when they never shared a value.
    public static func merge(_ rule: SyncRule, base: JSONValue?, mine: JSONValue?, theirs: JSONValue?, mineNewer: Bool) -> JSONValue? {
        if mine == theirs { return mine }
        if let base {
            if mine == base { return theirs }
            if theirs == base { return mine }
        }
        // Gone on one side, changed on the other.
        guard let mine, let theirs else { return base == nil ? (mine ?? theirs) : (mineNewer ? mine : theirs) }
        let newer = mineNewer ? mine : theirs
        switch rule {
        case .newest:
            return newer
        case .fields(let rules):
            guard let a = mine.objectValue, let b = theirs.objectValue else { return newer }
            return keyed(a, b, base?.objectValue, mineNewer) { rules[$0] ?? .newest }
        case .map(let each):
            guard let a = mine.objectValue, let b = theirs.objectValue else { return newer }
            return keyed(a, b, base?.objectValue, mineNewer) { _ in each }
        case .set:
            guard let a = mine.arrayValue, let b = theirs.arrayValue else { return newer }
            let had = base?.arrayValue ?? []
            var out = b.filter { !had.contains($0) || a.contains($0) }
            for one in a where !out.contains(one) && !had.contains(one) { out.append(one) }
            return .array(out)
        case .list(let id, let same, let each):
            guard let a = mine.arrayValue, let b = theirs.arrayValue else { return newer }
            return list(id: id, same: base == nil ? same : nil, each: each, base: base?.arrayValue ?? [], mine: a, theirs: b, mineNewer: mineNewer)
        }
    }

    private static func keyed(_ a: [String: JSONValue], _ b: [String: JSONValue], _ base: [String: JSONValue]?, _ mineNewer: Bool,
                              rule: (String) -> SyncRule) -> JSONValue {
        var out: [String: JSONValue] = [:]
        for key in Set(a.keys).union(b.keys) {
            if let one = merge(rule(key), base: base?[key], mine: a[key], theirs: b[key], mineNewer: mineNewer) { out[key] = one }
        }
        return .object(out)
    }

    private static func list(id: String, same: String?, each: SyncRule, base: [JSONValue], mine: [JSONValue], theirs: [JSONValue], mineNewer: Bool) -> JSONValue {
        func key(_ one: JSONValue) -> String { one[id]?.stringValue ?? one.serialized() }
        var mine = mine
        if let same {
            // The same thing under two ids: from here on it has the group's.
            let taken = Set(mine.map(key)), ids = Set(theirs.map(key))
            let named = Dictionary(theirs.compactMap { one in one[same]?.stringValue.map { ($0, key(one)) } }, uniquingKeysWith: { a, _ in a })
            var used: Set<String> = []
            for i in mine.indices where !ids.contains(key(mine[i])) {
                guard let mark = mine[i][same]?.stringValue, let to = named[mark], !taken.contains(to), used.insert(to).inserted else { continue }
                mine[i][id] = .string(to)
            }
        }
        func table(_ all: [JSONValue]) -> [String: JSONValue] { Dictionary(all.map { (key($0), $0) }, uniquingKeysWith: { first, _ in first }) }
        let was = table(base), a = table(mine), b = table(theirs)
        // The newer side's order leads. What only the other side has comes after the item it followed there.
        let (lead, other) = mineNewer ? (mine, theirs) : (theirs, mine)
        let inLead = mineNewer ? a : b, inOther = mineNewer ? b : a
        var order: [String] = []
        for one in lead where !order.contains(key(one)) {
            let k = key(one)
            // The other side took it away, and it was not changed here since.
            if inOther[k] == nil, let had = was[k], had == one { continue }
            order.append(k)
        }
        var before: String?
        for one in other {
            let k = key(one)
            defer { if order.contains(k) { before = k } }
            guard inLead[k] == nil, !order.contains(k) else { continue }
            if let had = was[k], had == one { continue }
            if let before, let at = order.firstIndex(of: before) { order.insert(k, at: at + 1) } else { order.append(k) }
        }
        return .array(order.compactMap { k in
            guard let x = a[k], let y = b[k] else { return a[k] ?? b[k] }
            return merge(each, base: was[k], mine: x, theirs: y, mineNewer: mineNewer)
        })
    }

    /// Keeps what a newer Kea wrote and this one does not know: fields of `base` that are not in `known` go back in.
    public static func keepUnknown(_ value: JSONValue, base: JSONValue?, known: Set<String>?) -> JSONValue {
        guard let known, var out = value.objectValue, let had = base?.objectValue else { return value }
        for (key, one) in had where !known.contains(key) && out[key] == nil { out[key] = one }
        return .object(out)
    }
}

/// Between Swift values and plain JSON.
public enum SyncJSON {
    /// `dates` as the thing's own file has them: a date a file rounds must not look like a change after a restart.
    public static func value(_ thing: some Encodable, dates: JSONEncoder.DateEncodingStrategy = .deferredToDate) -> JSONValue? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = dates
        guard let data = try? encoder.encode(thing) else { return nil }
        return try? JSONValue.parse(data)
    }

    public static func decode<T: Decodable>(_ type: T.Type, _ value: JSONValue?, dates: JSONDecoder.DateDecodingStrategy = .deferredToDate) -> T? {
        guard let value else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = dates
        return try? decoder.decode(type, from: Data(value.serialized().utf8))
    }
}
