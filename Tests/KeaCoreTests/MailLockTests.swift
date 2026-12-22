import CryptoKit
import SQLite3
import XCTest
@testable import KeaCore

/// Mail kept on the Mac is locked: nothing of it can be read from the files, the right key opens it again,
/// a wrong key harms nothing, and the sealed files survive what a power cut can do to them.
final class MailLockTests: XCTestCase {
    private var folder: URL!
    private let me = "ana@fernhill.example"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    /// Words that must never be found in any file.
    private let secretSubject = "Zebra crossing contract"
    private let secretBody = "PLUMBUS-9931 is the door code"

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-lock-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Helpers

    private func mail(_ uid: UInt32, subject: String, from: String = "priya@harbor.example") -> MailIncoming {
        MailIncoming(uid: uid, flags: [], messageID: "<m\(uid)@x>", inReplyTo: "", references: [], subject: subject,
                     from: MailPerson(name: "Priya Raman", address: from), to: [MailPerson(address: me)],
                     date: now.addingTimeInterval(-Double(uid)), size: 1200, hasAttachments: false, kind: "person")
    }

    private func filled(_ store: MailStore, mails: Int = 3) -> [Int64] {
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox")])
        let ids = store.upsert((1...mails).map { mail(UInt32($0), subject: $0 == 1 ? secretSubject : "Note \($0)") }, account: "work", mailbox: "INBOX", own: [me])
        store.saveBody(id: ids[0], raw: Data("Subject: \(secretSubject)\r\n\r\n\(secretBody)".utf8), facts: .init(text: secretBody, snippet: secretBody))
        return ids
    }

    /// Every file under the test folder, with its bytes.
    private func files() -> [(name: String, bytes: Data)] {
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        var out: [(String, Data)] = []
        while let url = walker?.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, let bytes = try? Data(contentsOf: url) else { continue }
            // Only the part under the test folder (which the system may reach by a longer path).
            let path = url.resolvingSymlinksInPath().path, root = folder.resolvingSymlinksInPath().path + "/"
            out.append((path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path, bytes))
        }
        return out
    }

    private func assertNothingReadable(file: StaticString = #filePath, line: UInt = #line) {
        let all = files()
        XCTAssertFalse(all.isEmpty, file: file, line: line)
        for (name, bytes) in all {
            for words in [secretSubject, secretBody, "PLUMBUS", "priya@harbor.example", "SQLite format 3", "CREATE TABLE"] {
                XCTAssertNil(bytes.range(of: Data(words.utf8)), "“\(words)” can be read in \(name)", file: file, line: line)
            }
        }
    }

    private func open(_ path: String, key: SymmetricKey) -> OpaquePointer? {
        LockedFiles.use(key, for: path)
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, LockedFiles.name) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        return db
    }

    @discardableResult
    private func exec(_ db: OpaquePointer?, _ sql: String) -> Int32 { sqlite3_exec(db, sql, nil, nil, nil) }

    /// The first column of the first row, and how the statement ended.
    private func ask(_ db: OpaquePointer?, _ sql: String) -> (text: String?, rc: Int32) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return (nil, sqlite3_errcode(db)) }
        defer { sqlite3_finalize(statement) }
        var first: String?
        var rc = sqlite3_step(statement)
        if rc == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) { first = String(cString: text) }
        while rc == SQLITE_ROW { rc = sqlite3_step(statement) }
        return (first, rc)
    }

    // MARK: The seal for whole files

    func testASealedFileOpensOnlyWithItsKeyAndItsName() throws {
        let seal = try XCTUnwrap(MailSeal(key: MailSeal.newKey()))
        let other = try XCTUnwrap(MailSeal(key: MailSeal.newKey()))
        let sealed = try XCTUnwrap(seal.seal(Data(secretBody.utf8), name: "raw/work/1"))
        XCTAssertNil(sealed.range(of: Data("PLUMBUS".utf8)))
        XCTAssertTrue(MailSeal.isSealed(sealed))
        XCTAssertEqual(seal.open(sealed, name: "raw/work/1"), Data(secretBody.utf8))
        XCTAssertNil(seal.open(sealed, name: "raw/work/2"), "moved under another mail's name")
        XCTAssertNil(other.open(sealed, name: "raw/work/1"), "another key")
        var changed = sealed
        changed[changed.count - 20] ^= 1
        XCTAssertNil(seal.open(changed, name: "raw/work/1"), "one changed bit")
        XCTAssertNil(seal.open(Data("plain text".utf8), name: "raw/work/1"))
        XCTAssertNil(MailSeal(key: Data(count: 16)), "a key of the wrong length is no key")
        XCTAssertNotEqual(seal.seal(Data("a".utf8), name: "n"), seal.seal(Data("a".utf8), name: "n"), "sealed anew each time")
    }

    func testAFilesOwnSizeFollowsFromItsSizeOnDisk() {
        XCTAssertEqual(LockedFiles.plainSize(0), 0)
        XCTAssertEqual(LockedFiles.plainSize(4124), 4096)
        XCTAssertEqual(LockedFiles.plainSize(4124 * 3), 4096 * 3)
        XCTAssertEqual(LockedFiles.plainSize(4124 + 28 + 10), 4096 + 10)
        XCTAssertEqual(LockedFiles.plainSize(28 + 1), 1)
        XCTAssertEqual(LockedFiles.plainSize(4124 + 20), 4096, "an end too short to be a slot counts for nothing")
        XCTAssertEqual(LockedFiles.plainSize(28), 0)
    }

    // MARK: The store

    func testNothingOfTheMailCanBeReadFromTheFiles() {
        let key = MailSeal.newKey()
        var store: MailStore? = MailStore(folder: folder, key: key)
        XCTAssertEqual(store?.isOpen, true)
        let ids = filled(store!)
        store?.queue(MailOutgoing(id: "o1", account: "work", sender: me, recipients: ["priya@harbor.example"], subject: secretSubject,
                                  raw: Data(secretBody.utf8), sendAt: now, answering: 0, created: now))
        XCTAssertEqual(store?.raw(id: ids[0]).flatMap { String(data: $0, encoding: .utf8) }?.contains(secretBody), true)
        // While it is open (the log and the database are both on disk), and after it is shut.
        assertNothingReadable()
        store = nil
        assertNothingReadable()
        XCTAssertTrue(MailStore.exists(in: folder))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("mail.sqlite").path))
    }

    func testTheSameKeyOpensItAgain() throws {
        let key = MailSeal.newKey()
        var store: MailStore? = MailStore(folder: folder, key: key)
        let ids = filled(store!)
        store = nil
        let again = MailStore(folder: folder, key: key)
        XCTAssertTrue(again.isOpen)
        let threads = again.threads(.inbox(account: nil), now: now)
        XCTAssertEqual(threads.count, 3)
        XCTAssertTrue(threads.contains { $0.latest.subject == secretSubject })
        XCTAssertEqual(again.raw(id: ids[0]).flatMap { String(data: $0, encoding: .utf8) }, "Subject: \(secretSubject)\r\n\r\n\(secretBody)")
        try XCTSkipUnless(again.hasWordSearch)
        XCTAssertEqual(again.threads(.search("PLUMBUS"), now: now).count, 1)
    }

    func testAWrongKeyOpensNothingAndHarmsNothing() {
        let key = MailSeal.newKey()
        var store: MailStore? = MailStore(folder: folder, key: key)
        let ids = filled(store!)
        // Not shut: what was written last is still only in the log, as after a crash.
        let before = files().filter { !$0.name.hasSuffix("-shm") }
        XCTAssertTrue(before.contains { $0.name == "mail.locked-wal" && !$0.bytes.isEmpty }, "the log holds the mail")

        let wrong = MailStore(folder: folder, key: MailSeal.newKey())
        XCTAssertFalse(wrong.isOpen)
        XCTAssertTrue(wrong.threads(.inbox(account: nil), now: now).isEmpty)
        XCTAssertNil(wrong.raw(id: ids[0]))
        wrong.saveMailboxes(account: "x", [MailBox(account: "x", path: "INBOX", name: "Inbox", role: "inbox")])
        let after = files().filter { !$0.name.hasSuffix("-shm") }
        XCTAssertEqual(before.map(\.name).sorted(), after.map(\.name).sorted())
        for (name, bytes) in before { XCTAssertEqual(after.first { $0.name == name }?.bytes, bytes, "\(name) was changed") }

        store = nil
        let right = MailStore(folder: folder, key: key)
        XCTAssertTrue(right.isOpen)
        XCTAssertEqual(right.threads(.inbox(account: nil), now: now).count, 3)
    }

    func testWithNoKeyNothingIsOpenedOrWritten() {
        let store = MailStore(folder: folder, key: nil)
        XCTAssertFalse(store.isOpen)
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox")])
        XCTAssertTrue(store.mailboxes().isEmpty)
        XCTAssertTrue(files().isEmpty)
    }

    func testMailThatCannotBeOpenedIsSetAsideForANewStart() {
        var store: MailStore? = MailStore(folder: folder, key: MailSeal.newKey())
        _ = filled(store!)
        store = nil
        MailStore.setAside(in: folder)
        XCTAssertFalse(MailStore.exists(in: folder))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("mail.unreadable").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("raw").path))
        let fresh = MailStore(folder: folder, key: MailSeal.newKey())
        XCTAssertTrue(fresh.isOpen)
        XCTAssertTrue(fresh.threads(.inbox(account: nil), now: now).isEmpty)
    }

    /// Kea's first build of Mail kept an ordinary database and plain mail sources. Both are locked on the first start.
    func testMailKeptUnlockedBeforeIsLockedAndTheUnlockedFilesGo() throws {
        // An old store: made as a locked one somewhere else, then copied out page by page into an ordinary database.
        let elsewhere = folder.appendingPathComponent("elsewhere")
        let firstKey = MailSeal.newKey()
        var first: MailStore? = MailStore(folder: elsewhere, key: firstKey)
        let ids = filled(first!)
        first?.snooze(thread: first!.threads(.inbox(account: nil), now: now)[0].latest.thread, account: "work", until: now.addingTimeInterval(3600))
        first = nil
        let lockedPath = elsewhere.appendingPathComponent(MailStore.fileName).path
        let old = folder.appendingPathComponent("old")
        try FileManager.default.createDirectory(at: old.appendingPathComponent("raw/work"), withIntermediateDirectories: true)
        let from = try XCTUnwrap(open(lockedPath, key: try XCTUnwrap(MailSeal(key: firstKey)).pages))
        var to: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(old.appendingPathComponent("mail.sqlite").path, &to, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let copy = try XCTUnwrap(sqlite3_backup_init(to, "main", from, "main"))
        XCTAssertEqual(sqlite3_backup_step(copy, -1), SQLITE_DONE)
        XCTAssertEqual(sqlite3_backup_finish(copy), SQLITE_OK)
        sqlite3_close(from)
        sqlite3_close(to)
        let source = Data("Subject: \(secretSubject)\r\n\r\n\(secretBody)".utf8)
        try source.write(to: old.appendingPathComponent("raw/work/\(ids[0]).eml"))
        try Data("left over".utf8).write(to: old.appendingPathComponent("raw/work/999999.eml"))
        try FileManager.default.removeItem(at: elsewhere)
        let plain = try Data(contentsOf: old.appendingPathComponent("mail.sqlite"))
        XCTAssertNotNil(plain.range(of: Data("SQLite format 3".utf8)), "the old store really is an ordinary database")
        XCTAssertNotNil(plain.range(of: Data(secretSubject.utf8)))

        // The new build starts on it, with a new key.
        var store: MailStore? = MailStore(folder: old, key: MailSeal.newKey())
        XCTAssertEqual(store?.isOpen, true)
        let threads = store!.threads(.snoozed, now: now)
        XCTAssertEqual(threads.count, 1, "what only this Mac knew came along")
        XCTAssertEqual(store!.mailboxes().map(\.path), ["INBOX"])
        XCTAssertEqual(store!.raw(id: ids[0]), source)
        // The left-over sources are sealed or removed in the background.
        let deadline = Date().addingTimeInterval(5)
        func unlockedLeft() -> [String] { files().map(\.name).filter { $0.hasSuffix(".eml") || $0.contains("mail.sqlite") } }
        while !unlockedLeft().isEmpty, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertEqual(unlockedLeft(), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.appendingPathComponent("raw/work/\(ids[0]).sealed").path))
        store = nil
        assertNothingReadable()
    }

    // MARK: The sealed files under SQLite

    func testALargeDatabaseStaysWholeInBothJournalModes() throws {
        let key = SymmetricKey(size: .bits256)
        for mode in ["WAL", "DELETE", "TRUNCATE"] {
            let path = folder.appendingPathComponent("big-\(mode).db").path
            var db = try XCTUnwrap(open(path, key: key))
            XCTAssertEqual(ask(db, "PRAGMA journal_mode=\(mode)").text?.uppercased(), mode)
            exec(db, "PRAGMA synchronous=FULL")
            XCTAssertEqual(exec(db, "CREATE TABLE notes (id INTEGER PRIMARY KEY, words TEXT, blob BLOB); CREATE INDEX notes_words ON notes (words)"), SQLITE_OK)
            for round in 0..<12 {
                exec(db, "BEGIN")
                for n in 0..<250 {
                    exec(db, "INSERT INTO notes (words, blob) VALUES ('round \(round) note \(n) \(secretBody)', randomblob(\(200 + (n * 37) % 3000)))")
                }
                XCTAssertEqual(exec(db, "COMMIT"), SQLITE_OK)
                XCTAssertEqual(exec(db, "UPDATE notes SET words = words || ' again' WHERE id % 7 = \(round % 7)"), SQLITE_OK)
                XCTAssertEqual(exec(db, "DELETE FROM notes WHERE id % 11 = \(round % 11)"), SQLITE_OK)
            }
            // A change that is taken back must leave no trace.
            exec(db, "BEGIN")
            exec(db, "DELETE FROM notes")
            XCTAssertEqual(exec(db, "ROLLBACK"), SQLITE_OK)
            let count = ask(db, "SELECT count(*) FROM notes").text
            XCTAssertNotEqual(count, "0")
            XCTAssertEqual(ask(db, "PRAGMA integrity_check").text, "ok", mode)
            XCTAssertEqual(exec(db, "VACUUM"), SQLITE_OK, mode)
            XCTAssertEqual(ask(db, "PRAGMA integrity_check").text, "ok", "\(mode) after vacuum")
            sqlite3_close(db)

            db = try XCTUnwrap(open(path, key: key))
            XCTAssertEqual(ask(db, "SELECT count(*) FROM notes").text, count, mode)
            XCTAssertEqual(ask(db, "PRAGMA integrity_check").text, "ok", "\(mode) opened again")
            sqlite3_close(db)
        }
        assertNothingReadable()
    }

    func testAnotherKeyCannotReadTheDatabase() throws {
        let path = folder.appendingPathComponent("one.db").path
        let key = SymmetricKey(size: .bits256), other = SymmetricKey(size: .bits256)
        let db = try XCTUnwrap(open(path, key: key))
        XCTAssertEqual(exec(db, "CREATE TABLE notes (words TEXT); INSERT INTO notes VALUES ('\(secretBody)')"), SQLITE_OK)
        sqlite3_close(db)
        XCTAssertTrue(LockedFiles.fits(key, path: path))
        XCTAssertFalse(LockedFiles.fits(other, path: path))
        XCTAssertTrue(LockedFiles.fits(other, path: path + ".none"), "no database yet: any key will do")
        if let wrong = open(path, key: other) {
            XCTAssertNil(ask(wrong, "SELECT words FROM notes").text)
            sqlite3_close(wrong)
        }
        // And without the layer, SQLite sees no database at all.
        var bare: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(path, &bare, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        XCTAssertNil(ask(bare, "SELECT words FROM notes").text)
        sqlite3_close(bare)
        let right = try XCTUnwrap(open(path, key: key))
        XCTAssertEqual(ask(right, "SELECT words FROM notes").text, secretBody)
        sqlite3_close(right)
    }

    /// A power cut can leave the end of the log half written. What was committed before must still be there,
    /// and the database must be sound.
    func testALogTornAtItsEndLosesNothingThatWasCommitted() throws {
        let key = SymmetricKey(size: .bits256)
        let path = folder.appendingPathComponent("live.db").path
        let db = try XCTUnwrap(open(path, key: key))
        exec(db, "PRAGMA journal_mode=WAL")
        exec(db, "PRAGMA synchronous=FULL")
        exec(db, "PRAGMA wal_autocheckpoint=0")
        XCTAssertEqual(exec(db, "CREATE TABLE notes (id INTEGER PRIMARY KEY, words TEXT)"), SQLITE_OK)
        for n in 0..<40 { XCTAssertEqual(exec(db, "INSERT INTO notes (words) VALUES ('note \(n) ' || hex(randomblob(600)))"), SQLITE_OK) }

        // A picture of the files as a crash would leave them: the database not yet caught up, everything in the log.
        for (index, damage) in ["cut", "flipped", "scrap"].enumerated() {
            let copy = folder.appendingPathComponent("crash-\(index).db").path
            try FileManager.default.copyItem(atPath: path, toPath: copy)
            var log = try Data(contentsOf: URL(fileURLWithPath: path + "-wal"))
            XCTAssertGreaterThan(log.count, LockedFiles.slot * 4)
            switch damage {
            case "cut": log.removeLast(700)
            case "flipped": for at in (log.count - 300)..<(log.count - 200) { log[at] ^= 0xFF }
            default: log.append(Data(repeating: 0xAB, count: 17))
            }
            try log.write(to: URL(fileURLWithPath: copy + "-wal"))
            let after = try XCTUnwrap(open(copy, key: key))
            XCTAssertEqual(ask(after, "PRAGMA integrity_check").text, "ok", damage)
            XCTAssertEqual(ask(after, "SELECT count(*) FROM notes").text, "40", "\(damage): every commit was on disk before the next began")
            XCTAssertEqual(exec(after, "INSERT INTO notes (words) VALUES ('after the crash')"), SQLITE_OK, damage)
            XCTAssertEqual(ask(after, "SELECT count(*) FROM notes").text, "41", damage)
            sqlite3_close(after)
        }

        // The other place a power cut can tear: the database's own first page, while it is copied out of the log.
        // The log still has the page, so nothing is lost.
        let torn = folder.appendingPathComponent("crash-first-page.db").path
        var main = try Data(contentsOf: URL(fileURLWithPath: path))
        XCTAssertGreaterThanOrEqual(main.count, LockedFiles.slot)
        for at in 2000..<2100 { main[at] ^= 0xFF }
        try main.write(to: URL(fileURLWithPath: torn))
        try FileManager.default.copyItem(atPath: path + "-wal", toPath: torn + "-wal")
        XCTAssertTrue(LockedFiles.fits(key, path: torn))
        let mended = try XCTUnwrap(open(torn, key: key))
        XCTAssertEqual(ask(mended, "PRAGMA integrity_check").text, "ok")
        XCTAssertEqual(ask(mended, "SELECT count(*) FROM notes").text, "40")
        sqlite3_close(mended)
        // With no log to take it from, the same damage is an error.
        let lost = folder.appendingPathComponent("lost-first-page.db").path
        try main.write(to: URL(fileURLWithPath: lost))
        XCTAssertFalse(LockedFiles.fits(key, path: lost))
        if let gone = open(lost, key: key) {
            XCTAssertNil(ask(gone, "SELECT count(*) FROM notes").text)
            sqlite3_close(gone)
        }
        sqlite3_close(db)
    }

    /// A changed byte in the database itself is an error, never wrong mail.
    func testAChangedByteInTheDatabaseIsNoticed() throws {
        let key = SymmetricKey(size: .bits256)
        let path = folder.appendingPathComponent("hurt.db").path
        var db = try XCTUnwrap(open(path, key: key))
        exec(db, "PRAGMA journal_mode=DELETE")
        XCTAssertEqual(exec(db, "CREATE TABLE notes (id INTEGER PRIMARY KEY, words TEXT)"), SQLITE_OK)
        exec(db, "BEGIN")
        for n in 0..<400 { exec(db, "INSERT INTO notes (words) VALUES ('note \(n) ' || hex(randomblob(300)))") }
        XCTAssertEqual(exec(db, "COMMIT"), SQLITE_OK)
        sqlite3_close(db)
        var bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        XCTAssertGreaterThan(bytes.count, LockedFiles.slot * 8)
        XCTAssertEqual(bytes.count % LockedFiles.slot, 0, "whole pages make whole slots")
        bytes[LockedFiles.slot * 5 + 100] ^= 1
        try bytes.write(to: URL(fileURLWithPath: path))
        db = try XCTUnwrap(open(path, key: key))
        let scan = ask(db, "SELECT sum(length(words)) FROM notes")
        XCTAssertNil(scan.text)
        XCTAssertEqual(scan.rc & 0xFF, SQLITE_IOERR)
        sqlite3_close(db)
    }
}
