import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// What stops a request. The status is what the client goes by; the message is for a person.
struct Refusal: Error {
    var status: Int
    var message: String
    var retryAfter: Int?

    static let missing = Refusal(status: 404, message: "This server does not know that group.")
    static let erased = Refusal(status: 410, message: "That group was erased.")
    static let closed = Refusal(status: 423, message: "That group moved to a new key.")
    static let full = Refusal(status: 507, message: "There is no room left for this group.")
    static let unsigned = Refusal(status: 401, message: "The request is not signed with this group's key.")
    static func bad(_ why: String) -> Refusal { Refusal(status: 400, message: why) }
    static func busy(_ seconds: Int) -> Refusal { Refusal(status: 429, message: "Too many requests. Try again soon.", retryAfter: seconds) }
}

struct Space: Sendable {
    enum State: Int, Sendable { case open, closed, erased }
    var id: String
    var key: Data
    var epoch: String
    var head: Int
    var bytes: Int
    var state: State
}

struct Row: Sendable, Equatable {
    var name: String
    var rev: Int
    var blob: Data
}

struct Put: Sendable {
    var name: String
    var base: Int
    var blob: Data
}

enum Answer: Sendable, Equatable { case kept(name: String, rev: Int), clash(Row) }

/// Every group's locked records, in one SQLite file. A record is a name, a number and bytes: this server cannot
/// read any of it. Losing the file loses nothing for good, as every device has a full copy and sends it again.
public actor Store {
    private nonisolated(unsafe) var db: OpaquePointer?
    /// Bytes one group may keep.
    let limit: Int
    /// Bytes all groups together may keep.
    let total: Int
    private var stored = 0
    /// What a record takes besides its bytes: its name twice, numbers and an index. It counts, or a million empty
    /// records would weigh nothing and fill the disk.
    static let rowCost = 250

    /// - Parameter place: a word for where the file lives (the machine). When it is another one than before, the
    ///   file was moved or put back from a copy of an earlier day. Every group then gets a new epoch, so that its
    ///   devices look at everything again and send what the copy does not have.
    public init(path: String, limit: Int, total: Int, place: String? = nil) throws {
        self.limit = limit
        self.total = total
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw Refusal(status: 500, message: "The data file could not be opened: \(path)")
        }
        for sql in [
            "PRAGMA auto_vacuum=INCREMENTAL", "PRAGMA journal_mode=WAL", "PRAGMA synchronous=FULL", "PRAGMA journal_size_limit=8000000", "PRAGMA busy_timeout=5000", "PRAGMA cache_size=-8000",
            """
            CREATE TABLE IF NOT EXISTS spaces(id TEXT PRIMARY KEY, key BLOB NOT NULL, epoch TEXT NOT NULL, head INTEGER NOT NULL DEFAULT 0,
            bytes INTEGER NOT NULL DEFAULT 0, state INTEGER NOT NULL DEFAULT 0, seen INTEGER NOT NULL) WITHOUT ROWID
            """,
            "CREATE TABLE IF NOT EXISTS rows(space TEXT NOT NULL, name TEXT NOT NULL, rev INTEGER NOT NULL, blob BLOB NOT NULL, UNIQUE(space, name))",
            "CREATE INDEX IF NOT EXISTS rows_rev ON rows(space, rev)",
            """
            CREATE TABLE IF NOT EXISTS nests(id TEXT PRIMARY KEY, key BLOB NOT NULL, editors BLOB NOT NULL, out BLOB NOT NULL, epoch TEXT NOT NULL, head INTEGER NOT NULL DEFAULT 0,
            bytes INTEGER NOT NULL DEFAULT 0, state INTEGER NOT NULL DEFAULT 0, seen INTEGER NOT NULL) WITHOUT ROWID
            """,
            "CREATE TABLE IF NOT EXISTS about(key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID",
        ] { guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Refusal(status: 500, message: "The data file could not be set up.") } }
        // A file from before records counted for more than their bytes.
        if sqlite3_exec(db, "SELECT 1", nil, nil, nil) == SQLITE_OK, Self.version(db) < 1 {
            for sql in ["DELETE FROM rows WHERE LENGTH(blob) = 0",
                        "UPDATE spaces SET bytes = (SELECT COALESCE(SUM(LENGTH(blob) + \(Self.rowCost)), 0) FROM rows WHERE space = spaces.id)",
                        "PRAGMA user_version=1"] {
                guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Refusal(status: 500, message: "The data file could not be set up.") }
            }
        }
        if let place, !place.isEmpty {
            let mark = Self.hex(place)
            for sql in ["UPDATE spaces SET epoch = lower(hex(randomblob(8))) WHERE EXISTS (SELECT 1 FROM about WHERE key = 'place' AND value <> '\(mark)')",
                        "UPDATE nests SET epoch = lower(hex(randomblob(8))) WHERE EXISTS (SELECT 1 FROM about WHERE key = 'place' AND value <> '\(mark)')",
                        "INSERT OR REPLACE INTO about(key, value) VALUES('place', '\(mark)')"] {
                guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Refusal(status: 500, message: "The data file could not be set up.") }
            }
        }
        var statement: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COALESCE(SUM(bytes), 0) FROM spaces", -1, &statement, nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW {
            stored = Int(sqlite3_column_int64(statement, 0))
        }
        sqlite3_finalize(statement)
    }

    deinit { sqlite3_close(db) }

    private static func hex(_ text: String) -> String { text.utf8.map { String(format: "%02x", $0) }.joined() }

    private static func version(_ db: OpaquePointer?) -> Int {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(statement, 0))
    }

    // MARK: Spaces

    func space(_ id: String) throws -> Space? {
        try query("SELECT id, key, epoch, head, bytes, state FROM spaces WHERE id = ?", [id]) { s in
            Space(id: Self.text(s, 0), key: Self.data(s, 1), epoch: Self.text(s, 2), head: Self.int(s, 3), bytes: Self.int(s, 4), state: .init(rawValue: Self.int(s, 5)) ?? .open)
        }.first
    }

    /// Makes the space, or gives the one that is there.
    func make(_ id: String, key: Data, now: Int) throws -> Space {
        if let had = try space(id) { return had }
        guard stored < total else { throw Refusal.full }
        // The epoch tells devices that this is a new space, also when one with the same name was here before.
        let epoch = (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        try run("INSERT INTO spaces(id, key, epoch, seen) VALUES(?, ?, ?, ?)", [id, key, epoch, now])
        return Space(id: id, key: key, epoch: epoch, head: 0, bytes: 0, state: .open)
    }

    func touch(_ id: String, now: Int) throws { try run("UPDATE spaces SET seen = ? WHERE id = ? AND seen < ?", [now, id, now - 3600]) }

    /// Newer than `since`, oldest first, up to about `size` bytes.
    func pull(_ id: String, since: Int, size: Int = 2_000_000) throws -> (space: Space, rows: [Row], more: Bool) {
        guard let space = try space(id) else { throw Refusal.missing }
        let (rows, more) = try newer(id, since: since, size: size)
        return (space, rows, more)
    }

    func newer(_ shelf: String, since: Int, size: Int) throws -> (rows: [Row], more: Bool) {
        var rows: [Row] = [], bytes = 0, more = false
        try each("SELECT name, rev, blob FROM rows WHERE space = ? AND rev > ? ORDER BY rev LIMIT 501", [shelf, since]) { s in
            let next = Int(sqlite3_column_bytes(s, 2))
            if rows.count == 500 || (!rows.isEmpty && bytes + next > size) { more = true; return false }
            rows.append(Row(name: Self.text(s, 0), rev: Self.int(s, 1), blob: Self.data(s, 2)))
            bytes += next
            return true
        }
        return (rows, more)
    }

    /// Takes changes. One made from an older copy than the one here is not taken: the newer copy goes back instead.
    /// After `most` bytes of those the rest is left without an answer, or a few names could ask for the whole space
    /// many times over. Devices send again what got no answer.
    func push(_ id: String, _ puts: [Put], now: Int, most: Int = 2_000_000) throws -> (space: Space, answers: [Answer]) {
        guard var space = try space(id) else { throw Refusal.missing }
        if space.state == .closed { throw Refusal.closed }
        if space.state == .erased { throw Refusal.erased }
        let before = space.bytes
        var answers: [Answer] = [], back = 0
        try exec("BEGIN IMMEDIATE")
        do {
            for put in puts {
                if back > most { break }
                let had = try query("SELECT name, rev, blob FROM rows WHERE space = ? AND name = ?", [id, put.name]) {
                    Row(name: Self.text($0, 0), rev: Self.int($0, 1), blob: Self.data($0, 2))
                }.first
                if let had, had.rev != put.base { answers.append(.clash(had)); back += had.blob.count; continue }
                if put.blob.isEmpty {
                    // Too old to keep. The other devices know that by themselves, so nothing of it stays.
                    if let had {
                        try run("DELETE FROM rows WHERE space = ? AND name = ?", [id, put.name])
                        space.bytes -= had.blob.count + Self.rowCost
                    }
                    answers.append(.kept(name: put.name, rev: space.head))
                    continue
                }
                let grows = put.blob.count - (had.map { $0.blob.count } ?? -Self.rowCost)
                // What makes room is always taken, also when the group is over its limit.
                if grows > 0, space.bytes + grows > limit || stored + space.bytes - before + grows > total { throw Refusal.full }
                space.bytes += grows
                space.head += 1
                try run("INSERT INTO rows(space, name, rev, blob) VALUES(?, ?, ?, ?) ON CONFLICT(space, name) DO UPDATE SET rev = excluded.rev, blob = excluded.blob",
                        [id, put.name, space.head, put.blob])
                answers.append(.kept(name: put.name, rev: space.head))
            }
            try run("UPDATE spaces SET head = ?, bytes = ?, seen = ? WHERE id = ?", [space.head, space.bytes, now, id])
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
        stored += space.bytes - before
        return (space, answers)
    }

    /// Lets go of every record but one. The space takes nothing more; that record tells the others where the group went.
    func close(_ id: String, keep: String) throws { try end(id, .closed, "DELETE FROM rows WHERE space = ? AND name <> ?", [id, keep]) }
    func erase(_ id: String) throws { try end(id, .erased, "DELETE FROM rows WHERE space = ?", [id]) }

    /// A closed space stays as it is: a device that was left out still has the old key, and must not be able to take
    /// away the record that tells the others where the group went.
    private func end(_ id: String, _ state: Space.State, _ delete: String, _ args: [Any]) throws {
        guard let space = try space(id) else { throw Refusal.missing }
        if space.state == .closed { throw Refusal.closed }
        if space.state == .erased { throw Refusal.erased }
        try exec("BEGIN IMMEDIATE")
        do {
            try run(delete, args)
            try run("UPDATE spaces SET state = ?, bytes = (SELECT COALESCE(SUM(LENGTH(blob) + \(Self.rowCost)), 0) FROM rows WHERE space = ?) WHERE id = ?", [state.rawValue, id, id])
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
        stored += (try self.space(id)?.bytes ?? 0) - space.bytes
        try exec("PRAGMA incremental_vacuum")
    }

    /// Groups no device asked about for a long time go. If one comes back, its devices send everything again.
    /// What is left of an erased or closed one stays a while longer: it stops a device that was off from starting it again.
    @discardableResult
    public func sweep(now: Int, days: Int = 180) throws -> Int {
        let old = try query("SELECT id FROM spaces WHERE seen < ? AND (state = 0 OR seen < ?)", [now - days * 86_400, now - 3 * days * 86_400]) { Self.text($0, 0) }
        for id in old {
            stored -= try space(id)?.bytes ?? 0
            try run("DELETE FROM rows WHERE space = ?", [id])
            try run("DELETE FROM spaces WHERE id = ?", [id])
        }
        if !old.isEmpty { try exec("PRAGMA incremental_vacuum") }
        return old.count
    }

    // MARK: SQLite

    static func text(_ s: OpaquePointer, _ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
    static func int(_ s: OpaquePointer, _ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }
    static func data(_ s: OpaquePointer, _ i: Int32) -> Data {
        let count = Int(sqlite3_column_bytes(s, i))
        return count > 0 ? sqlite3_column_blob(s, i).map { Data(bytes: $0, count: count) } ?? Data() : Data()
    }

    private func fault() -> Refusal {
        // 13: the disk is full.
        sqlite3_errcode(db) == SQLITE_FULL ? .full : Refusal(status: 500, message: "The data file could not be used.")
    }

    func query<T>(_ sql: String, _ args: [Any], _ read: (OpaquePointer) -> T) throws -> [T] {
        var out: [T] = []
        try each(sql, args) { out.append(read($0)); return true }
        return out
    }

    func run(_ sql: String, _ args: [Any]) throws { try each(sql, args) { _ in true } }
    func exec(_ sql: String) throws { guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw fault() } }

    /// Steps through the answer until it ends or `row` says stop.
    private func each(_ sql: String, _ args: [Any], _ row: (OpaquePointer) -> Bool) throws {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared else { throw fault() }
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, arg) in args.enumerated() {
            let at = Int32(i + 1)
            switch arg {
            case let v as Int: sqlite3_bind_int64(statement, at, Int64(v))
            case let v as Data where v.isEmpty: sqlite3_bind_zeroblob(statement, at, 0)
            case let v as Data: _ = v.withUnsafeBytes { sqlite3_bind_blob(statement, at, $0.baseAddress, Int32(v.count), copy) }
            case let v as String: sqlite3_bind_text(statement, at, v, -1, copy)
            default: throw Refusal(status: 500, message: "The data file could not be used.")
            }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: if !row(statement) { return }
            case SQLITE_DONE: return
            default: throw fault()
            }
        }
    }
}
