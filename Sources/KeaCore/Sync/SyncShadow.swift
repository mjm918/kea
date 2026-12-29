import Foundation
import SQLite3

/// When a change was made: the server's clock in milliseconds, and a counter for changes in the same one.
public struct SyncStamp: Comparable, Equatable, Sendable {
    public var ms: Int
    public var n: Int
    public init(_ ms: Int = 0, _ n: Int = 0) { self.ms = ms; self.n = n }

    /// The highest counter there is. After it the next millisecond begins.
    static let most = 1 << 32
    /// The first one that is later than this.
    var next: SyncStamp { n < Self.most ? SyncStamp(ms, n + 1) : SyncStamp(ms + 1, 0) }
    public static func < (a: SyncStamp, b: SyncStamp) -> Bool { (a.ms, a.n) < (b.ms, b.n) }
}

/// What this device knows of each record: the server's copy as it was last seen, the copy that was last put to use
/// here, and what changed here since. Records are kept as locked as they are on the server; only their kind and id
/// are readable.
final class SyncShadow: @unchecked Sendable {
    struct Row: Equatable {
        var name: String
        var kind: String
        var id: String
        /// The server's number for the copy in `blob`. 0: the server does not have it yet.
        var rev = 0
        /// The server's copy.
        var blob = Data()
        /// The copy last put to use here: what a three-way merge starts from.
        var base = Data()
        /// When the server's copy was made.
        var stamp = SyncStamp()
        /// A mark of the value here when it was last looked at. Empty: this device has no such thing.
        var hash = ""
        /// Changed here, not sent yet.
        var dirty = false
        var mine = SyncStamp()
        /// The server's copy is newer and was not put to use yet.
        var waiting = false
    }

    /// A row without its locked copies: what a look over a whole kind needs. A thousand pictures stay on the disk.
    struct Mark: Equatable {
        var name: String
        var id: String
        var rev: Int
        var hash: String
        var dirty: Bool
        /// The server's copy is known.
        var known: Bool
        /// When the server's copy was made.
        var stamp = SyncStamp()
    }

    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    init(path: URL) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw SyncError.refused(0, "Kea could not open its sync file.")
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        exec("PRAGMA journal_mode=WAL")
        exec("""
            CREATE TABLE IF NOT EXISTS rows(name TEXT PRIMARY KEY, kind TEXT NOT NULL, id TEXT NOT NULL, rev INTEGER NOT NULL DEFAULT 0,
            blob BLOB NOT NULL, base BLOB NOT NULL, ms INTEGER NOT NULL DEFAULT 0, n INTEGER NOT NULL DEFAULT 0, hash TEXT NOT NULL DEFAULT '',
            dirty INTEGER NOT NULL DEFAULT 0, mine_ms INTEGER NOT NULL DEFAULT 0, mine_n INTEGER NOT NULL DEFAULT 0, waiting INTEGER NOT NULL DEFAULT 0)
            """)
        exec("CREATE INDEX IF NOT EXISTS rows_kind ON rows(kind)")
        exec("CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    }

    deinit { sqlite3_close(db) }

    func all(_ kind: String? = nil) -> [Row] {
        lock.lock(); defer { lock.unlock() }
        return query("SELECT \(Self.columns) FROM rows" + (kind == nil ? "" : " WHERE kind = ?"), kind.map { [$0] } ?? [])
    }

    func marks(_ kind: String) -> [Mark] {
        lock.lock(); defer { lock.unlock() }
        var out: [Mark] = []
        each("SELECT name, id, rev, hash, dirty, length(blob) > 0, ms, n FROM rows WHERE kind = ?", [kind]) { s in
            out.append(Mark(name: Self.text(s, 0), id: Self.text(s, 1), rev: Self.int(s, 2), hash: Self.text(s, 3), dirty: Self.int(s, 4) == 1, known: Self.int(s, 5) == 1,
                            stamp: SyncStamp(Self.int(s, 6), Self.int(s, 7))))
        }
        return out
    }

    /// Notes that things changed here, without touching the copies.
    func note(_ kind: String, _ changes: [(mark: Mark, mine: SyncStamp)]) {
        guard !changes.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        for (mark, mine) in changes {
            run("INSERT OR IGNORE INTO rows(name, kind, id, blob, base) VALUES(?, ?, ?, ?, ?)", [mark.name, kind, mark.id, Data(), Data()])
            run("UPDATE rows SET hash = ?, dirty = 1, mine_ms = ?, mine_n = ? WHERE name = ?", [mark.hash, mine.ms, mine.n, mark.name])
        }
        exec("COMMIT")
    }

    func waitingCount(_ kind: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        var count = 0
        each("SELECT COUNT(*) FROM rows WHERE kind = ? AND waiting = 1", [kind]) { count = Self.int($0, 0) }
        return count
    }

    func row(_ name: String) -> Row? {
        lock.lock(); defer { lock.unlock() }
        return query("SELECT \(Self.columns) FROM rows WHERE name = ?", [name]).first
    }

    /// Nothing of the kind waits to go up or to be put to use.
    func isSettled(_ kind: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var count = 0
        each("SELECT COUNT(*) FROM rows WHERE kind = ? AND (waiting = 1 OR dirty = 1)", [kind]) { count = Self.int($0, 0) }
        return count == 0
    }

    func dirty() -> [Row] { query("SELECT \(Self.columns) FROM rows WHERE dirty = 1", []) }
    func waiting(_ kind: String) -> [Row] { query("SELECT \(Self.columns) FROM rows WHERE kind = ? AND waiting = 1", [kind]) }
    /// Records the server does not have (it started over), but had once.
    func unsent() -> [Row] { query("SELECT \(Self.columns) FROM rows WHERE rev = 0 AND dirty = 0 AND length(blob) > 0", []) }

    func save(_ rows: [Row]) {
        guard !rows.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        for r in rows {
            run("INSERT OR REPLACE INTO rows(\(Self.columns)) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                [r.name, r.kind, r.id, r.rev, r.blob, r.base, r.stamp.ms, r.stamp.n, r.hash, r.dirty ? 1 : 0, r.mine.ms, r.mine.n, r.waiting ? 1 : 0])
        }
        exec("COMMIT")
    }

    func save(_ row: Row) { save([row]) }

    func remove(_ names: [String]) {
        guard !names.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        for name in names { run("DELETE FROM rows WHERE name = ?", [name]) }
        exec("COMMIT")
    }

    /// Everything is as if the server had none of it.
    func forgetRevs() { lock.lock(); defer { lock.unlock() }; exec("UPDATE rows SET rev = 0") }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        exec("DELETE FROM rows"); exec("DELETE FROM meta"); exec("VACUUM")
    }

    /// Swaps every row for another set, in one go.
    func replaceAll(_ rows: [Row]) {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN"); exec("DELETE FROM rows"); exec("COMMIT")
        save(rows)
    }

    func meta(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        var out: String?
        each("SELECT value FROM meta WHERE key = ?", [key]) { out = Self.text($0, 0) }
        return out
    }

    func setMeta(_ key: String, _ value: String?) {
        lock.lock(); defer { lock.unlock() }
        if let value { run("INSERT OR REPLACE INTO meta(key, value) VALUES(?, ?)", [key, value]) } else { run("DELETE FROM meta WHERE key = ?", [key]) }
    }

    // MARK: SQLite

    private static let columns = "name, kind, id, rev, blob, base, ms, n, hash, dirty, mine_ms, mine_n, waiting"

    private static func text(_ s: OpaquePointer, _ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
    private static func data(_ s: OpaquePointer, _ i: Int32) -> Data {
        let count = Int(sqlite3_column_bytes(s, i))
        return count > 0 ? sqlite3_column_blob(s, i).map { Data(bytes: $0, count: count) } ?? Data() : Data()
    }
    private static func int(_ s: OpaquePointer, _ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }

    private func query(_ sql: String, _ args: [Any]) -> [Row] {
        lock.lock(); defer { lock.unlock() }
        var out: [Row] = []
        each(sql, args) { s in
            out.append(Row(name: Self.text(s, 0), kind: Self.text(s, 1), id: Self.text(s, 2), rev: Self.int(s, 3), blob: Self.data(s, 4), base: Self.data(s, 5),
                           stamp: SyncStamp(Self.int(s, 6), Self.int(s, 7)), hash: Self.text(s, 8), dirty: Self.int(s, 9) == 1,
                           mine: SyncStamp(Self.int(s, 10), Self.int(s, 11)), waiting: Self.int(s, 12) == 1))
        }
        return out
    }

    private func each(_ sql: String, _ args: [Any], _ row: (OpaquePointer) -> Void) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return }
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, arg) in args.enumerated() {
            let at = Int32(i + 1)
            switch arg {
            case let v as Int: sqlite3_bind_int64(statement, at, Int64(v))
            case let v as Data:
                if v.isEmpty { sqlite3_bind_zeroblob(statement, at, 0) }
                else { v.withUnsafeBytes { _ = sqlite3_bind_blob(statement, at, $0.baseAddress, Int32(v.count), copy) } }
            default: sqlite3_bind_text(statement, at, "\(arg)", -1, copy)
            }
        }
        while sqlite3_step(statement) == SQLITE_ROW { row(statement) }
    }

    private func run(_ sql: String, _ args: [Any]) { each(sql, args) { _ in } }
    private func exec(_ sql: String) { sqlite3_exec(db, sql, nil, nil, nil) }
}
