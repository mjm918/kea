import Foundation
import SQLite3

/// Mail kept on this Mac: every account's folders and messages, with search over all of it.
/// The server stays the truth for what exists; this is the copy that makes lists instant and mail readable offline.
/// What only this Mac knows (snoozes, the yes-or-no on a sender, mail waiting to go out) lives here too.
///
/// All of it is locked: the database's pages and every mail's source are sealed with a key the app keeps in the
/// Mac's Keychain (see `MailSeal` and `LockedFiles`). Another app that reads these files finds no mail in them.
public final class MailStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private let folder: URL
    private let seal: MailSeal?
    public private(set) var hasWordSearch = false
    /// The second word index is there: words are also found in their other forms.
    public private(set) var hasStemSearch = false
    /// Some conversations are held back for Undo right now.
    private var holding = false
    /// Accounts that were removed while Kea runs. A visit to the server that was under way when its account
    /// went must not write the mail back: nothing is saved for these any more, until `admit` says otherwise.
    private var forgotten = Set<String>()

    /// The database's file. Its bytes are sealed.
    public static let fileName = "mail.locked"
    /// How Kea kept mail at first, unlocked. Found once, moved into the locked file, and removed.
    static let oldFileName = "mail.sqlite"

    /// False when the mail kept here could not be opened: no key was given, or the key is not the one it was locked with.
    /// Then nothing is read and nothing is written.
    public var isOpen: Bool { db != nil }

    /// True when a locked database is in `folder`.
    public static func exists(in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(fileName).path)
    }

    /// Whether `key` is the one the mail in `folder` was locked with. True too when no mail is kept there yet.
    public static func keyFits(_ key: Data, in folder: URL) -> Bool {
        guard let seal = MailSeal(key: key) else { return false }
        return LockedFiles.fits(seal.pages, path: folder.appendingPathComponent(fileName).path)
    }

    /// Puts mail that can no longer be opened (its key is gone) out of the way, so a new store can start.
    /// The database is kept under another name, in case its key turns up; the sealed sources are removed
    /// (they come from the server again).
    public static func setAside(in folder: URL) {
        let manager = FileManager.default
        let path = folder.appendingPathComponent(fileName).path
        for suffix in ["", "-wal", "-shm", "-journal"] {
            let kept = folder.appendingPathComponent("mail.unreadable" + suffix).path
            try? manager.removeItem(atPath: kept)
            try? manager.moveItem(atPath: path + suffix, toPath: kept)
        }
        try? manager.removeItem(at: folder.appendingPathComponent("raw"))
    }

    /// - Parameter key: 32 secret bytes that lock everything kept here. With none, the store stays shut.
    public init(folder: URL, key: Data?) {
        self.folder = folder
        seal = key.flatMap { MailSeal(key: $0) }
        guard let seal else { return }
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        // Sealed or not, the files are nobody else's business.
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let path = folder.appendingPathComponent(Self.fileName).path
        let old = folder.appendingPathComponent(Self.oldFileName).path
        if manager.fileExists(atPath: old) {
            // Its lists move into the locked file. The unlocked file goes whether that worked or not:
            // what it held comes from the server again, and nothing unlocked stays behind.
            if !manager.fileExists(atPath: path) { Self.lockOld(old, into: path, with: seal) }
            for suffix in ["", "-wal", "-shm", "-journal"] { try? manager.removeItem(atPath: old + suffix) }
        }
        guard LockedFiles.fits(seal.pages, path: path), LockedFiles.use(seal.pages, for: path),
              sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, LockedFiles.name) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            return
        }
        // Nothing SQLite sets aside for itself goes to disk unsealed.
        exec("PRAGMA temp_store=MEMORY")
        exec("PRAGMA journal_mode=WAL")
        // Every commit reaches the disk before the next one starts. The sealed files count on it: see `LockedFiles`.
        exec("PRAGMA synchronous=FULL")
        guard exec("SELECT count(*) FROM sqlite_master") else {
            sqlite3_close(db)
            db = nil
            return
        }
        exec("""
        CREATE TABLE IF NOT EXISTS mailboxes (
            account TEXT NOT NULL, path TEXT NOT NULL, name TEXT NOT NULL, role TEXT NOT NULL DEFAULT '',
            uidvalidity INTEGER NOT NULL DEFAULT 0, uidnext INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (account, path))
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS messages (
            id INTEGER PRIMARY KEY AUTOINCREMENT, account TEXT NOT NULL, mailbox TEXT NOT NULL, role TEXT NOT NULL DEFAULT '',
            uid INTEGER NOT NULL, message_id TEXT NOT NULL DEFAULT '', in_reply_to TEXT NOT NULL DEFAULT '', refs TEXT NOT NULL DEFAULT '',
            thread TEXT NOT NULL, subject TEXT NOT NULL DEFAULT '', from_name TEXT NOT NULL DEFAULT '', from_addr TEXT NOT NULL DEFAULT '',
            to_json TEXT NOT NULL DEFAULT '[]', cc_json TEXT NOT NULL DEFAULT '[]', reply_to TEXT NOT NULL DEFAULT '',
            date REAL NOT NULL, size INTEGER NOT NULL DEFAULT 0, flags TEXT NOT NULL DEFAULT '',
            seen INTEGER NOT NULL DEFAULT 0, flagged INTEGER NOT NULL DEFAULT 0, answered INTEGER NOT NULL DEFAULT 0, draft INTEGER NOT NULL DEFAULT 0,
            attach INTEGER NOT NULL DEFAULT 0, snippet TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL DEFAULT 'person',
            asks INTEGER NOT NULL DEFAULT 0, mine INTEGER NOT NULL DEFAULT 0, direct INTEGER NOT NULL DEFAULT 0,
            code TEXT NOT NULL DEFAULT '', link TEXT NOT NULL DEFAULT '', headers TEXT NOT NULL DEFAULT '{}', has_body INTEGER NOT NULL DEFAULT 0,
            UNIQUE (account, mailbox, uid))
        """)
        exec("CREATE INDEX IF NOT EXISTS messages_thread ON messages (account, thread)")
        exec("CREATE INDEX IF NOT EXISTS messages_role ON messages (role, date)")
        exec("CREATE INDEX IF NOT EXISTS messages_mid ON messages (account, message_id)")
        exec("CREATE INDEX IF NOT EXISTS messages_from ON messages (from_addr)")
        // A folder can hold all the mail there ever was. The few mails that still wait for their text are found
        // without reading the whole folder.
        // Names from builds that were tried and never went out.
        for name in ["messages_no_text", "messages_filed_no_text", "messages_unread"] { exec("DROP INDEX IF EXISTS \(name)") }
        // A folder's mail in the order it came: a folder can hold all the mail there ever was.
        exec("CREATE INDEX IF NOT EXISTS messages_box_date ON messages (account, mailbox, date)")
        // The same for unread mail: the numbers beside the lists count it on every look.
        exec("CREATE INDEX IF NOT EXISTS messages_unread_kind ON messages (role, kind, account, thread) WHERE seen = 0")
        // The lists of one sort of mail ("receipt"), in the order it came.
        exec("CREATE INDEX IF NOT EXISTS messages_kind ON messages (role, kind, date)")
        exec("CREATE TABLE IF NOT EXISTS thread_ids (account TEXT NOT NULL, message_id TEXT NOT NULL, thread TEXT NOT NULL, PRIMARY KEY (account, message_id))")
        exec("CREATE INDEX IF NOT EXISTS thread_ids_thread ON thread_ids (account, thread)")
        exec("CREATE TABLE IF NOT EXISTS snoozes (account TEXT NOT NULL, thread TEXT NOT NULL, until REAL NOT NULL, PRIMARY KEY (account, thread))")
        // Which mail a group of the person's own making holds, and which groups are kept out of the inbox lists.
        exec("CREATE TABLE IF NOT EXISTS group_mail (grp TEXT NOT NULL, message INTEGER NOT NULL, PRIMARY KEY (grp, message)) WITHOUT ROWID")
        exec("CREATE INDEX IF NOT EXISTS group_mail_message ON group_mail (message)")
        exec("CREATE TABLE IF NOT EXISTS group_out (grp TEXT PRIMARY KEY) WITHOUT ROWID")
        // The meaning of each mail, as made on this Mac, for questions that share no word with the answer.
        exec("CREATE TABLE IF NOT EXISTS mail_meaning (id INTEGER PRIMARY KEY, vec BLOB NOT NULL)")
        // Mail the Mac's model was already asked about for a group, so it is asked once.
        exec("CREATE TABLE IF NOT EXISTS group_judged (grp TEXT NOT NULL, message INTEGER NOT NULL, PRIMARY KEY (grp, message)) WITHOUT ROWID")
        exec("CREATE TABLE IF NOT EXISTS senders (address TEXT PRIMARY KEY, verdict TEXT NOT NULL DEFAULT '', pictures INTEGER NOT NULL DEFAULT 0)")
        // Who decided a mail's kind: '' the rules guessed, 'rule' the rules were sure, 'model', 'you', or 'sender'
        // (the person's rule for that sender).
        addColumn("kind_by", to: "messages", "TEXT NOT NULL DEFAULT ''")
        exec("CREATE TABLE IF NOT EXISTS sender_kinds (address TEXT PRIMARY KEY, kind TEXT NOT NULL) WITHOUT ROWID")
        // A model read the mail: with which reading (0 is never), and its few words on why it sorted it so.
        addColumn("judged", to: "messages", "INTEGER NOT NULL DEFAULT 0")
        addColumn("why", to: "messages", "TEXT NOT NULL DEFAULT ''")
        // Whether a mail's meaning is made (for "close in meaning"), marked on the mail itself: the few that
        // wait are found without reading all the mail and all the meanings.
        if addColumn("meant", to: "messages", "INTEGER NOT NULL DEFAULT 0") {
            exec("UPDATE messages SET meant = 1 WHERE id IN (SELECT id FROM mail_meaning)")
        }
        exec("CREATE INDEX IF NOT EXISTS messages_no_meaning ON messages (date) WHERE has_body = 1 AND meant = 0")
        keepFiled()
        // Conversations filed a moment ago, while Undo can still bring them back. A Kea that quit in that moment
        // never moved them: they show again.
        exec("CREATE TABLE IF NOT EXISTS held (account TEXT NOT NULL, thread TEXT NOT NULL, PRIMARY KEY (account, thread)) WITHOUT ROWID")
        exec("CREATE TABLE IF NOT EXISTS invite_answers (uid TEXT PRIMARY KEY, answer TEXT NOT NULL, out TEXT NOT NULL DEFAULT '', at REAL NOT NULL DEFAULT 0) WITHOUT ROWID")
        // A reminder to look again at a mail you sent. "queued" until the mail has really gone, then "waiting", then "due".
        exec("""
        CREATE TABLE IF NOT EXISTS followups (id TEXT PRIMARY KEY, account TEXT NOT NULL, message_id TEXT NOT NULL DEFAULT '',
            people TEXT NOT NULL DEFAULT '', subject TEXT NOT NULL DEFAULT '', sent REAL NOT NULL DEFAULT 0, due REAL NOT NULL DEFAULT 0,
            days INTEGER NOT NULL DEFAULT 0, state TEXT NOT NULL DEFAULT 'queued')
        """)
        exec("DELETE FROM held")
        exec("""
        CREATE TABLE IF NOT EXISTS people (address TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', written INTEGER NOT NULL DEFAULT 0,
            received INTEGER NOT NULL DEFAULT 0, last REAL NOT NULL DEFAULT 0)
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS outbox (id TEXT PRIMARY KEY, account TEXT NOT NULL, sender TEXT NOT NULL, recipients TEXT NOT NULL,
            subject TEXT NOT NULL DEFAULT '', raw BLOB NOT NULL, send_at REAL NOT NULL, state TEXT NOT NULL DEFAULT 'waiting',
            error TEXT NOT NULL DEFAULT '', answering INTEGER NOT NULL DEFAULT 0, created REAL NOT NULL, origin TEXT NOT NULL DEFAULT '?')
        """)
        // Rows written before this column was there say "?": where their quoted mail came from is not known.
        addColumn("origin", to: "outbox", "TEXT NOT NULL DEFAULT '?'")
        exec("""
        CREATE TABLE IF NOT EXISTS pending (id INTEGER PRIMARY KEY AUTOINCREMENT, account TEXT NOT NULL, mailbox TEXT NOT NULL, uid INTEGER NOT NULL,
            kind TEXT NOT NULL, argument TEXT NOT NULL DEFAULT '', tries INTEGER NOT NULL DEFAULT 0)
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS pop_mail (account TEXT NOT NULL, uidl TEXT NOT NULL, message INTEGER NOT NULL DEFAULT 0,
            got REAL NOT NULL DEFAULT 0, listed REAL NOT NULL DEFAULT 0, place INTEGER NOT NULL DEFAULT 0, size INTEGER NOT NULL DEFAULT 0,
            doomed INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (account, uidl))
        """)
        // JMAP names a mail with a word of its own. Here each one gets a number, the same in every folder it sits in.
        exec("""
        CREATE TABLE IF NOT EXISTS jmap_mail (account TEXT NOT NULL, email TEXT NOT NULL, uid INTEGER NOT NULL, blob TEXT NOT NULL DEFAULT '',
            PRIMARY KEY (account, email)) WITHOUT ROWID
        """)
        exec("CREATE UNIQUE INDEX IF NOT EXISTS jmap_mail_uid ON jmap_mail (account, uid)")
        // Where a JMAP server's list of changes was read up to.
        exec("CREATE TABLE IF NOT EXISTS jmap_state (account TEXT NOT NULL, kind TEXT NOT NULL, state TEXT NOT NULL, PRIMARY KEY (account, kind)) WITHOUT ROWID")
        hasWordSearch = exec("CREATE VIRTUAL TABLE IF NOT EXISTS mail_words USING fts5(subject, people, body, tokenize='unicode61 remove_diacritics 2')")
        // The same words a second time, each cut down to its stem by the search index itself, so a word is found in
        // any of its forms: "payslips" finds "Payslip". Kea keeps no list of words or endings for this. Only the
        // index is kept here, not the text again; it is filled from mail_words (see `fillStems`).
        hasStemSearch = hasWordSearch && exec("""
        CREATE VIRTUAL TABLE IF NOT EXISTS mail_stems USING fts5(subject, people, body, content='', contentless_delete=1,
            tokenize='porter unicode61 remove_diacritics 2')
        """)
        trustOnlySentMail()
        lockOldSources()
    }

    deinit { sqlite3_close(db) }

    /// Copies an unlocked database, page by page, into a new locked one.
    /// - Returns: false when it could not be done; then no locked file is left behind.
    @discardableResult
    private static func lockOld(_ old: String, into path: String, with seal: MailSeal) -> Bool {
        let manager = FileManager.default
        let fresh = path + ".new"
        func clear() { for suffix in ["", "-wal", "-shm", "-journal"] { try? manager.removeItem(atPath: fresh + suffix) } }
        clear()
        guard LockedFiles.use(seal.pages, for: fresh) else { return false }
        defer { LockedFiles.forget(fresh) }
        var from: OpaquePointer?, to: OpaquePointer?
        var done = false
        if sqlite3_open_v2(old, &from, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
           sqlite3_open_v2(fresh, &to, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, LockedFiles.name) == SQLITE_OK,
           let copy = sqlite3_backup_init(to, "main", from, "main") {
            let step = sqlite3_backup_step(copy, -1)
            done = sqlite3_backup_finish(copy) == SQLITE_OK && step == SQLITE_DONE
        }
        sqlite3_close(from)
        sqlite3_close(to)
        guard done, (try? manager.moveItem(atPath: fresh, toPath: path)) != nil else {
            clear()
            return false
        }
        clear()
        return true
    }

    /// Mail sources saved before mail was locked are sealed one at a time, off the main thread.
    private func lockOldSources() {
        let root = folder.appendingPathComponent("raw")
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let manager = FileManager.default
            for account in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
                for file in (try? manager.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "eml" {
                    guard let self else { return }
                    guard let id = Int64(file.deletingPathExtension().lastPathComponent) else {
                        try? manager.removeItem(at: file)
                        continue
                    }
                    // Reading it seals it. A source no mail here belongs to is just removed.
                    if self.raw(id: id) == nil { try? manager.removeItem(at: file) }
                }
            }
        }
    }

    // MARK: Folders

    /// Takes the server's list of folders: new ones are added, ones that are gone lose their mail here too.
    public func saveMailboxes(account: String, _ boxes: [MailBox]) {
        lock.lock(); defer { lock.unlock() }
        guard !forgotten.contains(account) else { return }
        exec("BEGIN")
        let old = Set(queryRows("SELECT path FROM mailboxes WHERE account = ?", [account]).compactMap { $0[0] as? String })
        for box in boxes {
            run("""
            INSERT INTO mailboxes (account, path, name, role) VALUES (?, ?, ?, ?)
            ON CONFLICT (account, path) DO UPDATE SET name = excluded.name, role = excluded.role
            """, [account, box.path, box.name, box.role])
            run("UPDATE messages SET role = ? WHERE account = ? AND mailbox = ? AND role != ?", [box.role, account, box.path, box.role])
            // A folder that is no longer Sent or Drafts holds no mail of yours.
            if !Self.ownFolders.contains(box.role) {
                run("UPDATE messages SET mine = 0 WHERE account = ? AND mailbox = ? AND mine = 1", [account, box.path])
            }
        }
        for gone in old.subtracting(boxes.map(\.path)) {
            dropMessages(account: account, mailbox: gone)
            run("DELETE FROM mailboxes WHERE account = ? AND path = ?", [account, gone])
        }
        exec("COMMIT")
    }

    public func mailboxes(account: String? = nil) -> [MailBox] {
        lock.lock(); defer { lock.unlock() }
        let rows = account.map { queryRows("SELECT account, path, name, role, uidvalidity, uidnext FROM mailboxes WHERE account = ? ORDER BY name", [$0]) }
            ?? queryRows("SELECT account, path, name, role, uidvalidity, uidnext FROM mailboxes ORDER BY account, name", [])
        return rows.map { MailBox(account: text($0[0]), path: text($0[1]), name: text($0[2]), role: text($0[3]), uidValidity: int($0[4]), uidNext: int($0[5])) }
    }

    public func mailbox(account: String, role: String) -> MailBox? {
        mailboxes(account: account).first { $0.role == role }
    }

    public func mailbox(account: String, path: String) -> MailBox? {
        mailboxes(account: account).first { $0.path == path }
    }

    /// Notes where the server's numbering stands. A new `uidValidity` means every number changed: the folder's
    /// mail is dropped here and fetched again.
    /// - Returns: true when the folder was emptied.
    @discardableResult
    public func setMailboxState(account: String, path: String, uidValidity: Int64, uidNext: Int64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let old = queryRows("SELECT uidvalidity FROM mailboxes WHERE account = ? AND path = ?", [account, path]).first.map { int($0[0]) } ?? 0
        let changed = old != 0 && old != uidValidity
        if changed { dropMessages(account: account, mailbox: path) }
        run("UPDATE mailboxes SET uidvalidity = ?, uidnext = ? WHERE account = ? AND path = ?", [uidValidity, uidNext, account, path])
        return changed
    }

    // MARK: Messages

    /// Adds mail from the server's list, or updates the flags of mail already here.
    /// - Parameter own: the user's own addresses, to tell their mail from everyone else's.
    /// - Returns: the rows that are new.
    @discardableResult
    public func upsert(_ incoming: [MailIncoming], account: String, mailbox: String, own: [String]) -> [Int64] {
        lock.lock(); defer { lock.unlock() }
        guard !forgotten.contains(account) else { return [] }
        let role = queryRows("SELECT role FROM mailboxes WHERE account = ? AND path = ?", [account, mailbox]).first.map { text($0[0]) } ?? ""
        let mine = Set(own.map { $0.lowercased() })
        let always = Dictionary(queryRows("SELECT address, kind FROM sender_kinds", []).map { (text($0[0]), text($0[1])) }, uniquingKeysWith: { a, _ in a })
        var added: [Int64] = []
        exec("BEGIN")
        for mail in incoming {
            if let row = queryRows("SELECT id FROM messages WHERE account = ? AND mailbox = ? AND uid = ?", [account, mailbox, Int64(mail.uid)]).first {
                writeFlags(id: int(row[0]), mail.flags)
                continue
            }
            let thread = threadFor(mail, account: account)
            let from = mail.from.address.lowercased()
            // Anyone can write your address on a mail they send you. So a mail is yours only in Sent and Drafts,
            // where nobody else can put mail. Everywhere else it is shown with its sender and checked like any other.
            let fromMe = mine.contains(from) && Self.ownFolders.contains(role)
            let direct = mail.to.contains { mine.contains($0.address.lowercased()) }
            let flags = Set(mail.flags.map { $0.lowercased() })
            run("""
            INSERT INTO messages (account, mailbox, role, uid, message_id, in_reply_to, refs, thread, subject, from_name, from_addr, to_json, cc_json,
                reply_to, date, size, flags, seen, flagged, answered, draft, attach, kind, mine, direct, headers)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [account, mailbox, role, Int64(mail.uid), mail.messageID, mail.inReplyTo, mail.references.joined(separator: " "), thread,
                  mail.subject, mail.from.name, from, json(mail.to), json(mail.cc), mail.replyTo, mail.date.timeIntervalSince1970, mail.size,
                  mail.flags.joined(separator: " "), flags.contains("\\seen") ? 1 : 0, flags.contains("\\flagged") ? 1 : 0,
                  flags.contains("\\answered") ? 1 : 0, flags.contains("\\draft") || role == "drafts" ? 1 : 0, mail.hasAttachments ? 1 : 0,
                  mail.kind, fromMe ? 1 : 0, direct ? 1 : 0, json(mail.headers)])
            let id = sqlite3_last_insert_rowid(db)
            added.append(id)
            if !fromMe, let kind = always[from] { run("UPDATE messages SET kind = ?, kind_by = 'sender' WHERE id = ?", [kind, id]) }
            if hasWordSearch {
                let people = ([mail.from] + mail.to + mail.cc).map { $0.name + " " + $0.address }.joined(separator: " ")
                saveWords(id: id, subject: mail.subject, people: people, body: "")
            }
            let when = mail.date.timeIntervalSince1970
            if fromMe {
                // "People you have written to" get a louder notice and skip the screener. Only mail in Sent proves
                // that you wrote.
                if role == "sent" {
                    for person in mail.to + mail.cc where !person.address.isEmpty { notePerson(person, written: true, when: when) }
                }
            } else if !from.isEmpty, !mine.contains(from) {
                notePerson(MailPerson(name: mail.from.name, address: from), written: false, when: when)
            }
        }
        exec("COMMIT")
        return added
    }

    /// The conversation a new mail belongs to: the one any mail it names is in, else a new one.
    private func threadFor(_ mail: MailIncoming, account: String) -> String {
        var ids = ([mail.messageID, mail.inReplyTo] + mail.references).filter { !$0.isEmpty }
        if !mail.serverThread.isEmpty { ids.append("server:" + mail.serverThread) }
        var found: [String] = []
        for id in ids {
            if let row = queryRows("SELECT thread FROM thread_ids WHERE account = ? AND message_id = ?", [account, id]).first {
                let thread = text(row[0])
                if !found.contains(thread) { found.append(thread) }
            }
        }
        let thread = found.first ?? UUID().uuidString
        // A mail that names two conversations joins them into one.
        for other in found.dropFirst() {
            run("UPDATE messages SET thread = ? WHERE account = ? AND thread = ?", [thread, account, other])
            run("UPDATE thread_ids SET thread = ? WHERE account = ? AND thread = ?", [thread, account, other])
            run("UPDATE OR REPLACE snoozes SET thread = ? WHERE account = ? AND thread = ?", [thread, account, other])
        }
        for id in ids {
            run("INSERT OR REPLACE INTO thread_ids (account, message_id, thread) VALUES (?, ?, ?)", [account, id, thread])
        }
        return thread
    }

    /// The only folders whose mail can be yours: nobody but you (and Kea for you) files mail there.
    static let ownFolders: Set<String> = ["sent", "drafts"]

    /// Adds a column to a table made by an older Kea.
    /// A mail under All Mail (Gmail keeps every mail there once more) is "filed" when no copy of it lies in the
    /// inbox, in Sent or in Drafts: then it is archived mail, and its text is fetched under All Mail. The mark
    /// is kept on the mail and set by the database itself whenever mail comes, goes or moves, so no list has to
    /// ask about every mail of All Mail one by one.
    private func keepFiled() {
        let twin = { (who: String) in
            "NOT EXISTS (SELECT 1 FROM messages i WHERE i.account = \(who).account AND i.message_id = \(who).message_id AND i.role IN ('inbox', 'sent', 'drafts'))"
        }
        if addColumn("filed", to: "messages", "INTEGER NOT NULL DEFAULT 0") {
            exec("UPDATE messages SET filed = \(twin("messages")) WHERE role = 'all'")
        }
        exec("""
        CREATE TRIGGER IF NOT EXISTS messages_filed_added AFTER INSERT ON messages BEGIN
            UPDATE messages SET filed = 0 WHERE NEW.role IN ('inbox', 'sent', 'drafts') AND account = NEW.account AND message_id = NEW.message_id AND role = 'all' AND filed = 1;
            UPDATE messages SET filed = \(twin("NEW")) WHERE NEW.role = 'all' AND id = NEW.id;
        END
        """)
        exec("""
        CREATE TRIGGER IF NOT EXISTS messages_filed_removed AFTER DELETE ON messages WHEN OLD.role IN ('inbox', 'sent', 'drafts') BEGIN
            UPDATE messages SET filed = \(twin("OLD")) WHERE account = OLD.account AND message_id = OLD.message_id AND role = 'all';
        END
        """)
        exec("""
        CREATE TRIGGER IF NOT EXISTS messages_filed_moved AFTER UPDATE OF account, role, message_id ON messages BEGIN
            UPDATE messages SET filed = \(twin("OLD")) WHERE account = OLD.account AND message_id = OLD.message_id AND role = 'all';
            UPDATE messages SET filed = \(twin("NEW")) WHERE account = NEW.account AND message_id = NEW.message_id AND role = 'all';
            UPDATE messages SET filed = 0 WHERE id = NEW.id AND role != 'all' AND filed != 0;
        END
        """)
        exec("CREATE INDEX IF NOT EXISTS messages_filed ON messages (date) WHERE role = 'all' AND filed = 1")
        // Mail whose text is not here yet, with all that is asked about it: it is counted and picked from the
        // index alone, and the index is empty once the text is in.
        exec("CREATE INDEX IF NOT EXISTS messages_waiting ON messages (account, mailbox, date, size, filed, role) WHERE has_body = 0")
    }

    /// - Returns: true when the column was added just now.
    @discardableResult
    private func addColumn(_ column: String, to table: String, _ kind: String) -> Bool {
        let has = queryRows("PRAGMA table_info(\(table))", []).contains { text($0[1]) == column }
        if !has { exec("ALTER TABLE \(table) ADD COLUMN \(column) \(kind)") }
        return !has
    }

    /// Mail saved before 0.2.0 took the From line's word for it. Once: mail outside Sent and Drafts stops counting
    /// as yours, and who you have written to is counted again from Sent alone.
    private func trustOnlySentMail() {
        let version = queryRows("PRAGMA user_version", []).first.map { int($0[0]) } ?? 0
        guard version < 1 else { return }
        exec("BEGIN")
        exec("UPDATE messages SET mine = 0 WHERE mine = 1 AND role NOT IN ('sent', 'drafts')")
        exec("UPDATE people SET written = 0")
        var written: [String: Int] = [:]
        for row in queryRows("SELECT to_json, cc_json FROM messages WHERE role = 'sent' AND mine = 1", []) {
            for person in people(text(row[0])) + people(text(row[1])) where !person.address.isEmpty { written[person.address.lowercased(), default: 0] += 1 }
        }
        for (address, count) in written {
            run("INSERT INTO people (address, written) VALUES (?, ?) ON CONFLICT (address) DO UPDATE SET written = excluded.written", [address, count])
        }
        exec("PRAGMA user_version = 1")
        exec("COMMIT")
    }

    /// Kea up to 0.2.0 took an answer in a talk about a login, or a webinar's passcode, for sign-in mail. Once:
    /// every mail it sorted as a code or sign-in mail is read again with the rules of now, and a code or link
    /// kept from mail that is not sign-in mail is dropped.
    /// - Parameter trusted: for an account, the names its provider signs its sender checks with.
    /// - Returns: how many mails changed.
    @discardableResult
    public func sortCodesAgain(own: [String], trusted: (String) -> [String] = { _ in [] }) -> Int {
        lock.lock(); defer { lock.unlock() }
        guard isOpen, (queryRows("PRAGMA user_version", []).first.map { int($0[0]) } ?? 0) < 2 else { return 0 }
        var changed = 0
        for old in rows("WHERE kind = 'code'", []) {
            var kind = old.kind, code = old.code, link = old.link
            if old.hasBody, let raw = raw(id: old.id) {
                let facts = MailDigest.facts(raw, row: old, own: own, trusted: trusted(old.account))
                kind = facts.kind ?? kind
                code = facts.code
                link = facts.link
            } else {
                // Only its headers are here: they are enough to tell an answer from a mail a machine sent.
                var headers = old.headers.map { MailHeader($0.key, $0.value) }
                if !old.inReplyTo.isEmpty { headers.append(MailHeader("In-Reply-To", old.inReplyTo)) }
                let facts = MailFacts(headers: headers, from: old.from, to: old.to, cc: old.cc, subject: old.subject, date: old.date, mine: own)
                kind = MailSort.kind(of: facts).kind.rawValue
                if kind != "code" { code = ""; link = "" }
            }
            guard kind != old.kind || code != old.code || link != old.link else { continue }
            run("UPDATE messages SET kind = ?, code = ?, link = ? WHERE id = ?", [kind, code, link, old.id])
            changed += 1
        }
        exec("PRAGMA user_version = 2")
        return changed
    }

    // MARK: Held back for Undo

    /// Hides conversations from every list and count, without moving them. The move itself comes when Undo's time
    /// is over; until then nothing is told to the server and nothing is lost.
    public func hold(_ threads: [(account: String, thread: String)]) {
        lock.lock(); defer { lock.unlock() }
        for item in threads { run("INSERT OR IGNORE INTO held (account, thread) VALUES (?, ?)", [item.account, item.thread]) }
        holding = (queryRows("SELECT COUNT(*) FROM held", []).first.map { int($0[0]) } ?? 0) > 0
    }

    /// Shows held conversations again: Undo, or just before they really move.
    public func release(_ threads: [(account: String, thread: String)]) {
        lock.lock(); defer { lock.unlock() }
        for item in threads { run("DELETE FROM held WHERE account = ? AND thread = ?", [item.account, item.thread]) }
        holding = (queryRows("SELECT COUNT(*) FROM held", []).first.map { int($0[0]) } ?? 0) > 0
    }

    public var heldCount: Int {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT COUNT(*) FROM held", []).first.map { Int(int($0[0])) } ?? 0
    }

    // MARK: Who sorted a mail

    private func among(_ accounts: [String]) -> (String, [Any]) {
        (" AND account IN (" + accounts.map { _ in "?" }.joined(separator: ",") + ")", accounts)
    }

    /// Inbox mail of these accounts that no model has read yet, or only an older reading did, newest first.
    /// Sign-in mail is never among it: only the rules say what that is.
    ///
    /// Mail that shows in Needs Reply by an old guess comes first: that list is the one you act on, so it is
    /// put right before anything else. `shownOnly` gives just that mail. `before` leaves out newer mail.
    public func toRead(since: Date, before: Date? = nil, version: Int, accounts: [String], limit: Int, shownOnly: Bool = false) -> [MailRow] {
        lock.lock(); defer { lock.unlock() }
        guard !accounts.isEmpty else { return [] }
        let (sql, args) = among(accounts)
        let shown = "(kind = 'person' AND asks = 1 AND answered = 0)"
        return rows("WHERE role = 'inbox' AND mine = 0 AND has_body = 1 AND judged < ? AND kind != 'code' AND date > ? AND date <= ?" + sql
                    + (shownOnly ? " AND " + shown : "") + " ORDER BY " + shown + " DESC, date DESC LIMIT ?",
                    [version, since.timeIntervalSince1970, (before ?? .distantFuture).timeIntervalSince1970] + args + [limit])
    }

    /// How much inbox mail still waits for a model to read it.
    public func toReadCount(since: Date, before: Date? = nil, version: Int, accounts: [String], shownOnly: Bool = false) -> Int {
        lock.lock(); defer { lock.unlock() }
        guard !accounts.isEmpty else { return 0 }
        let (sql, args) = among(accounts)
        return queryRows("SELECT COUNT(*) FROM messages WHERE role = 'inbox' AND mine = 0 AND has_body = 1 AND judged < ? AND kind != 'code' AND date > ? AND date <= ?" + sql
                         + (shownOnly ? " AND kind = 'person' AND asks = 1 AND answered = 0" : ""),
                         [version, since.timeIntervalSince1970, (before ?? .distantFuture).timeIntervalSince1970] + args).first.map { Int(int($0[0])) } ?? 0
    }

    /// A mail was looked at and no model's word came of it: it goes back to what the rules say, also where an
    /// earlier reading by a model said something else. What you decided, and sign-in mail, stay as they are.
    /// The rules' "it asks you something" counts only for mail sent straight to you. True when the mail moved.
    @discardableResult
    public func setRulesRead(_ id: Int64, kind: String, sure: Bool, asks: Bool, version: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard MailKind(rawValue: kind) != nil,
              let before = queryRows("SELECT kind, asks, kind_by, direct FROM messages WHERE id = ?", [id]).first else { return false }
        let fixed = ["you", "sender"].contains(text(before[2])) || text(before[0]) == "code" || kind == "code"
        if !fixed { run("UPDATE messages SET kind = ?, kind_by = ?, why = '' WHERE id = ?", [kind, sure ? "rule" : "", id]) }
        let final = fixed ? text(before[0]) : kind
        let asksNow = final == "person" && asks && int(before[3]) != 0
        run("UPDATE messages SET asks = ?, judged = ? WHERE id = ?", [asksNow ? 1 : 0, version, id])
        return final != text(before[0]) || asksNow != (int(before[1]) != 0)
    }

    /// Keeps what a model said about a mail: its kind, whether a human waits for your answer, and why.
    /// The kind stays as it is where you decided it (by hand, or by your rule for the sender) and for sign-in
    /// mail. True when the mail moved to another list.
    @discardableResult
    public func setRead(_ id: Int64, kind: String, asks: Bool, why: String, version: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard MailKind(rawValue: kind) != nil, kind != "code",
              let before = queryRows("SELECT kind, asks, kind_by FROM messages WHERE id = ?", [id]).first else { return false }
        let fixed = ["you", "sender"].contains(text(before[2])) || text(before[0]) == "code"
        if !fixed { run("UPDATE messages SET kind = ?, kind_by = 'model', why = ?, code = '', link = '' WHERE id = ?", [kind, why, id]) }
        let final = fixed ? text(before[0]) : kind
        let asksNow = final == "person" && asks
        run("UPDATE messages SET asks = ?, judged = ? WHERE id = ?", [asksNow ? 1 : 0, version, id])
        return final != text(before[0]) || asksNow != (int(before[1]) != 0)
    }

    /// Notes that mail was looked at and nothing changes: sign-in mail, or an answer that named no kind.
    public func markRead(_ ids: [Int64], version: Int) {
        lock.lock(); defer { lock.unlock() }
        // No model said whether it needs an answer, so the rules' word stays, and that counts only for mail sent
        // straight to you. (Mail you sent keeps its own word: whether you wait.)
        for id in ids { run("UPDATE messages SET judged = ?, asks = CASE WHEN mine = 0 AND direct = 0 THEN 0 ELSE asks END WHERE id = ?", [version, id]) }
    }

    /// Who decided a mail's kind, the model's words on why, and whether a model read it at all.
    public func sortNote(_ id: Int64) -> (by: String, why: String, read: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard let row = queryRows("SELECT kind_by, why, judged FROM messages WHERE id = ?", [id]).first else { return ("", "", false) }
        return (text(row[0]), text(row[1]), int(row[2]) > 0)
    }

    /// Mail you put in a group by hand, newest first. What a model learns your taste from.
    public func handSorted(limit: Int) -> [MailRow] {
        lock.lock(); defer { lock.unlock() }
        return rows("WHERE kind_by = 'you' AND mine = 0 ORDER BY date DESC LIMIT ?", [limit])
    }

    /// The groups you put a sender's mail in by hand, most first. (Not what a model said: it would only hear itself.)
    public func handCounts(from address: String, accounts: [String]? = nil) -> [(kind: String, count: Int)] {
        lock.lock(); defer { lock.unlock() }
        if let accounts, accounts.isEmpty { return [] }
        let only = accounts.map { " AND account IN (" + $0.map { _ in "?" }.joined(separator: ",") + ")" } ?? ""
        return queryRows("SELECT kind, COUNT(*) FROM messages WHERE from_addr = ? AND mine = 0 AND kind_by = 'you'\(only) GROUP BY kind ORDER BY COUNT(*) DESC",
                         [address.lowercased()] + (accounts ?? [])).map { (text($0[0]), Int(int($0[1]))) }
    }

    /// Mail you sent that no model has read yet, newest first: it says whether you wait for an answer.
    public func sentToRead(since: Date, version: Int, accounts: [String], limit: Int) -> [MailRow] {
        lock.lock(); defer { lock.unlock() }
        guard !accounts.isEmpty else { return [] }
        let (sql, args) = among(accounts)
        return rows("WHERE role = 'sent' AND has_body = 1 AND judged < ? AND date > ?" + sql + " ORDER BY date DESC LIMIT ?",
                    [version, since.timeIntervalSince1970] + args + [limit])
    }

    /// Keeps what a model said about a mail you sent: whether you wait for an answer to it, and for what.
    public func setSentRead(_ id: Int64, waits: Bool, why: String, version: Int) {
        lock.lock(); defer { lock.unlock() }
        run("UPDATE messages SET asks = ?, why = ?, judged = ? WHERE id = ? AND role = 'sent'", [waits ? 1 : 0, why, version, id])
    }

    /// Every mail since then is read by a model once more. What you sorted by hand keeps its group.
    public func readAgain(since: Date) {
        lock.lock(); defer { lock.unlock() }
        run("UPDATE messages SET judged = 0 WHERE role IN ('inbox', 'sent') AND date > ?", [since.timeIntervalSince1970])
    }

    /// Sets the kind of mail and notes who decided: "rule", "model", "you" or "sender". Mail that stops being
    /// sign-in mail loses its code and link, so neither is ever offered to a page.
    public func setKind(_ kind: String, by: String, ids: [Int64]) {
        lock.lock(); defer { lock.unlock() }
        guard MailKind(rawValue: kind) != nil else { return }
        for id in ids {
            // A model's reason was for the group it chose. Mail moved to People is read again: only there does
            // "needs your answer" count, and a model that took it for a machine's mail never said.
            run("UPDATE messages SET kind = ?, kind_by = ?, why = '', judged = CASE WHEN ? = 'person' AND kind != 'person' THEN 0 ELSE judged END WHERE id = ?", [kind, by, kind, id])
            if kind != "code" { run("UPDATE messages SET code = '', link = '' WHERE id = ?", [id]) }
        }
    }

    // MARK: Sync

    /// A mail as other devices can know it too: by its Message-ID, not by the number it has here.
    public struct SyncMail: Equatable, Sendable {
        public var id: Int64
        public var account: String
        public var messageID: String
        public var date: Date
        public var size: Int
        public var kind: String
        /// "s" read, "f" flagged, "a" answered.
        public var marks: String
    }

    private func syncMail(_ clause: String, _ args: [Any]) -> [SyncMail] {
        queryRows("SELECT id, account, message_id, date, size, kind, seen, flagged, answered FROM messages WHERE message_id != '' AND " + clause, args).map { row in
            SyncMail(id: int(row[0]), account: text(row[1]), messageID: text(row[2]), date: Date(timeIntervalSince1970: row[3] as? Double ?? 0),
                     size: Int(int(row[4])), kind: text(row[5]),
                     marks: (int(row[6]) > 0 ? "s" : "") + (int(row[7]) > 0 ? "f" : "") + (int(row[8]) > 0 ? "a" : ""))
        }
    }

    /// Every mail of an account in one sort of folder, or in all but the trash.
    public func syncMail(account: String, role: String? = nil) -> [SyncMail] {
        lock.lock(); defer { lock.unlock() }
        if let role { return syncMail("account = ? AND role = ? AND has_body = 1", [account, role]) }
        return syncMail("account = ? AND role NOT IN ('trash', 'drafts', 'sent')", [account])
    }

    /// Mail the person put in a group by hand.
    public func syncSorted() -> [SyncMail] {
        lock.lock(); defer { lock.unlock() }
        return syncMail("kind_by = 'you'", [])
    }

    /// The mail that has this Message-ID, in every folder it is in.
    public func syncFind(account: String, messageID: String) -> [SyncMail] {
        lock.lock(); defer { lock.unlock() }
        return syncMail("account = ? AND message_id = ?", [account, messageID])
    }

    /// Who decided the kind of a mail.
    public func kindBy(_ id: Int64) -> String {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT kind_by FROM messages WHERE id = ?", [id]).first.map { text($0[0]) } ?? ""
    }

    /// The person's own rules: mail from a sender always gets one kind.
    public func senderKinds() -> [(address: String, kind: String)] {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT address, kind FROM sender_kinds ORDER BY address", []).map { (text($0[0]), text($0[1])) }
    }

    public func senderKind(_ address: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT kind FROM sender_kinds WHERE address = ?", [address.lowercased()]).first.map { text($0[0]) }
    }

    /// Makes or removes the rule for a sender. A new rule also moves the sender's mail that is here already.
    /// Removing it leaves that mail where it is and gives it back to the rules for the next look.
    public func setSenderKind(_ address: String, kind: String?) {
        lock.lock(); defer { lock.unlock() }
        let address = address.lowercased()
        guard !address.isEmpty else { return }
        guard let kind, MailKind(rawValue: kind) != nil else {
            run("DELETE FROM sender_kinds WHERE address = ?", [address])
            run("UPDATE messages SET kind_by = '', judged = 0 WHERE from_addr = ? AND kind_by = 'sender'", [address])
            return
        }
        run("INSERT INTO sender_kinds (address, kind) VALUES (?, ?) ON CONFLICT (address) DO UPDATE SET kind = excluded.kind", [address, kind])
        run("UPDATE messages SET why = '', judged = CASE WHEN ? = 'person' AND kind != 'person' THEN 0 ELSE judged END WHERE from_addr = ? AND mine = 0", [kind, address])
        run("UPDATE messages SET kind = ?, kind_by = 'sender' WHERE from_addr = ? AND mine = 0", [kind, address])
        if kind != "code" { run("UPDATE messages SET code = '', link = '' WHERE from_addr = ? AND mine = 0", [address]) }
    }

    /// For tests of the step above: a mail marked as sign-in mail, the way an older Kea could leave it.
    func asAnOlderKeaSortedIt(ids: [Int64], code: String) {
        lock.lock(); defer { lock.unlock() }
        for id in ids { run("UPDATE messages SET kind = 'code', code = ? WHERE id = ?", [code, id]) }
        exec("PRAGMA user_version = 1")
    }

    /// For tests of the step above: marks saved mail the way an older Kea did, which believed every From line.
    func asAnOlderKeaLeftIt(own: [String]) {
        lock.lock(); defer { lock.unlock() }
        for address in own {
            for row in queryRows("SELECT to_json FROM messages WHERE from_addr = ? AND mine = 0", [address.lowercased()]) {
                for person in people(text(row[0])) { notePerson(person, written: true, when: 0) }
            }
            run("UPDATE messages SET mine = 1 WHERE from_addr = ?", [address.lowercased()])
        }
        exec("ALTER TABLE outbox DROP COLUMN origin")
        exec("PRAGMA user_version = 0")
    }

    private func notePerson(_ person: MailPerson, written: Bool, when: Double) {
        let address = person.address.lowercased()
        run("""
        INSERT INTO people (address, name, written, received, last) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT (address) DO UPDATE SET
            name = CASE WHEN excluded.name != '' AND excluded.last >= people.last THEN excluded.name ELSE people.name END,
            written = people.written + excluded.written, received = people.received + excluded.received, last = MAX(people.last, excluded.last)
        """, [address, person.name, written ? 1 : 0, written ? 0 : 1, when])
    }

    private func writeFlags(id: Int64, _ flags: [String]) {
        let set = Set(flags.map { $0.lowercased() })
        run("UPDATE messages SET flags = ?, seen = ?, flagged = ?, answered = ? WHERE id = ?",
            [flags.joined(separator: " "), set.contains("\\seen") ? 1 : 0, set.contains("\\flagged") ? 1 : 0, set.contains("\\answered") ? 1 : 0, id])
    }

    /// Takes the server's word on flags for mail already here.
    public func setFlags(account: String, mailbox: String, _ flags: [(uid: UInt32, flags: [String])]) {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        for item in flags {
            // Most flags are what they were: only a change is written.
            if let row = queryRows("SELECT id, flags FROM messages WHERE account = ? AND mailbox = ? AND uid = ?", [account, mailbox, Int64(item.uid)]).first,
               text(row[1]) != item.flags.joined(separator: " ") {
                writeFlags(id: int(row[0]), item.flags)
            }
        }
        exec("COMMIT")
    }

    /// Changes one flag here at once, so the list answers the click without waiting for the server.
    public func setFlag(_ flag: String, on: Bool, ids: [Int64]) {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        for id in ids {
            guard let row = queryRows("SELECT flags FROM messages WHERE id = ?", [id]).first else { continue }
            var flags = text(row[0]).split(separator: " ").map(String.init).filter { $0.lowercased() != flag.lowercased() }
            if on { flags.append(flag) }
            writeFlags(id: id, flags)
        }
        exec("COMMIT")
    }

    public func uids(account: String, mailbox: String) -> [UInt32] {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT uid FROM messages WHERE account = ? AND mailbox = ? ORDER BY uid", [account, mailbox]).map { UInt32(int($0[0])) }
    }

    /// The numbers of a folder's newest mail, lowest first: at most this many.
    public func uids(account: String, mailbox: String, newest: Int) -> [UInt32] {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT uid FROM messages WHERE account = ? AND mailbox = ? ORDER BY uid DESC LIMIT ?", [account, mailbox, newest])
            .map { UInt32(int($0[0])) }.reversed()
    }

    /// The numbers of a folder's mail that lie in a stretch, lowest first.
    public func uids(account: String, mailbox: String, in range: ClosedRange<UInt32>) -> [UInt32] {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT uid FROM messages WHERE account = ? AND mailbox = ? AND uid >= ? AND uid <= ? ORDER BY uid",
                         [account, mailbox, Int64(range.lowerBound), Int64(range.upperBound)]).map { UInt32(int($0[0])) }
    }

    /// Mail the server no longer has in this folder.
    public func remove(account: String, mailbox: String, uids: [UInt32]) {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        for uid in uids {
            for row in queryRows("SELECT id FROM messages WHERE account = ? AND mailbox = ? AND uid = ?", [account, mailbox, Int64(uid)]) {
                dropMessage(id: int(row[0]), account: account)
            }
        }
        exec("COMMIT")
    }

    /// Takes mail out of the lists at once (it was archived, moved or deleted here); the server hears next.
    public func removeNow(ids: [Int64]) {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        for id in ids {
            guard let row = queryRows("SELECT account FROM messages WHERE id = ?", [id]).first else { continue }
            dropMessage(id: id, account: text(row[0]))
        }
        exec("COMMIT")
    }

    private func dropMessage(id: Int64, account: String) {
        run("DELETE FROM messages WHERE id = ?", [id])
        dropWords(id: id)
        // A number can be given to a new mail later: nothing of the old one may stay under it.
        for table in ["group_mail", "group_judged"] { run("DELETE FROM \(table) WHERE message = ?", [id]) }
        run("DELETE FROM mail_meaning WHERE id = ?", [id])
        try? FileManager.default.removeItem(at: rawFile(id: id, account: account))
        try? FileManager.default.removeItem(at: oldRawFile(id: id, account: account))
    }

    private func dropMessages(account: String, mailbox: String) {
        for row in queryRows("SELECT id FROM messages WHERE account = ? AND mailbox = ?", [account, mailbox]) { dropMessage(id: int(row[0]), account: account) }
    }

    /// Forgets an account: its folders, its mail and what waited to go out.
    public func forget(account: String) {
        lock.lock(); defer { lock.unlock() }
        forgotten.insert(account)
        exec("BEGIN")
        if hasWordSearch { run("DELETE FROM mail_words WHERE rowid IN (SELECT id FROM messages WHERE account = ?)", [account]) }
        if hasStemSearch { run("DELETE FROM mail_stems WHERE rowid IN (SELECT id FROM messages WHERE account = ?)", [account]) }
        for table in ["group_mail", "group_judged"] { run("DELETE FROM \(table) WHERE message IN (SELECT id FROM messages WHERE account = ?)", [account]) }
        run("DELETE FROM mail_meaning WHERE id IN (SELECT id FROM messages WHERE account = ?)", [account])
        for table in ["messages", "mailboxes", "thread_ids", "snoozes", "outbox", "pending", "pop_mail", "followups", "jmap_mail", "jmap_state"] { run("DELETE FROM \(table) WHERE account = ?", [account]) }
        exec("COMMIT")
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("raw").appendingPathComponent(Self.safe(account)))
    }

    /// An account by this name is set up: its mail is saved from now on. Only needed for a name that was
    /// forgotten before; a new account gets a new name.
    public func admit(account: String) {
        lock.lock(); defer { lock.unlock() }
        forgotten.remove(account)
    }

    // MARK: Bodies

    private static func safe(_ name: String) -> String {
        String(name.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
    }

    /// A mail's whole source, sealed.
    private func rawFile(id: Int64, account: String) -> URL {
        folder.appendingPathComponent("raw").appendingPathComponent(Self.safe(account)).appendingPathComponent("\(id).sealed")
    }

    /// Where a source was kept before mail was locked.
    private func oldRawFile(id: Int64, account: String) -> URL {
        folder.appendingPathComponent("raw").appendingPathComponent(Self.safe(account)).appendingPathComponent("\(id).eml")
    }

    /// What a sealed source is bound to: it opens only as this mail's.
    private func rawName(id: Int64, account: String) -> String { "raw/\(account)/\(id)" }

    /// What reading a mail's body found out about it.
    public struct BodyFacts: Sendable {
        public var text: String
        public var snippet: String
        public var kind: String?
        public var asks: Bool
        public var code: String
        public var link: String
        public var hasAttachments: Bool?
        /// True when the rules were sure of the kind. False leaves the mail for a model to look at.
        public var kindSure: Bool

        public init(text: String, snippet: String, kind: String? = nil, asks: Bool = false, code: String = "", link: String = "", hasAttachments: Bool? = nil,
                    kindSure: Bool = false) {
            self.kindSure = kindSure
            self.text = text
            self.snippet = snippet
            self.kind = kind
            self.asks = asks
            self.code = code
            self.link = link
            self.hasAttachments = hasAttachments
        }
    }

    /// Keeps a mail's whole source on disk, and what was learned from it in the lists and the search.
    public func saveBody(id: Int64, raw: Data, facts: BodyFacts) {
        lock.lock()
        guard let row = queryRows("SELECT account, subject, from_name, from_addr, to_json, cc_json FROM messages WHERE id = ?", [id]).first else {
            lock.unlock()
            return
        }
        lock.unlock()
        // The file is sealed and written with the lock open: old mail comes in by the thousand, and the lists
        // are read meanwhile.
        let account = text(row[0])
        let file = rawFile(id: id, account: account)
        guard let sealed = seal?.seal(raw, name: rawName(id: id, account: account)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? sealed.write(to: file, options: .atomic)
        try? FileManager.default.removeItem(at: oldRawFile(id: id, account: account))
        lock.lock(); defer { lock.unlock() }
        // The mail went while its file was written: the file goes too.
        guard queryRows("SELECT 1 FROM messages WHERE id = ?", [id]).first != nil else {
            try? FileManager.default.removeItem(at: file)
            // Its account went: the folder that was made again for this file goes too.
            if forgotten.contains(account) { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            return
        }
        // What was learned is written in one go: one trip to the disk for a mail, not ten.
        exec("BEGIN")
        defer { exec("COMMIT") }
        // Once a model has said whether the mail waits for an answer, the rules do not say it again.
        run("UPDATE messages SET has_body = 1, meant = 0, snippet = ?, asks = CASE WHEN judged > 0 THEN asks ELSE ? END, code = ?, link = ? WHERE id = ?",
            [facts.snippet, facts.asks ? 1 : 0, facts.code, facts.link, id])
        // The rules do not undo what the person, their rule for a sender, or a model decided.
        if let kind = facts.kind {
            run("UPDATE messages SET kind = ?, kind_by = ? WHERE id = ? AND kind_by IN ('', 'rule')", [kind, facts.kindSure ? "rule" : "", id])
        }
        // A code or a link stays only with sign-in mail.
        run("UPDATE messages SET code = '', link = '' WHERE id = ? AND kind != 'code'", [id])
        if let attach = facts.hasAttachments { run("UPDATE messages SET attach = ? WHERE id = ?", [attach ? 1 : 0, id]) }
        if hasWordSearch {
            let people = ([MailPerson(name: text(row[2]), address: text(row[3]))] + people(text(row[4])) + people(text(row[5])))
                .map { $0.name + " " + $0.address }.joined(separator: " ")
            saveWords(id: id, subject: text(row[1]), people: people, body: String(facts.text.prefix(200_000)))
        }
        // Its text is here now: its meaning is made again from the whole of it.
        run("DELETE FROM mail_meaning WHERE id = ?", [id])
    }

    /// The whole source of a mail, when it was fetched.
    public func raw(id: Int64) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard let seal, let row = queryRows("SELECT account FROM messages WHERE id = ?", [id]).first else { return nil }
        let account = text(row[0])
        let file = rawFile(id: id, account: account), name = rawName(id: id, account: account)
        if let sealed = try? Data(contentsOf: file) { return seal.open(sealed, name: name) }
        // Saved before mail was locked: seal it now, and remove the unlocked copy.
        let old = oldRawFile(id: id, account: account)
        guard let plain = try? Data(contentsOf: old) else { return nil }
        if let sealed = seal.seal(plain, name: name), (try? sealed.write(to: file, options: .atomic)) != nil {
            try? FileManager.default.removeItem(at: old)
        }
        return plain
    }

    /// Mail in a folder whose body is not here yet, newest first.
    /// - Parameter filedOnly: for All Mail, which holds every mail of the inbox and of Sent once more: only
    ///   mail that lies nowhere else. The rest gets its text under the inbox or Sent, once.
    public func withoutBody(account: String, mailbox: String, limit: Int, smallerThan: Int, filedOnly: Bool = false) -> [MailRow] {
        lock.lock(); defer { lock.unlock() }
        return rows("INDEXED BY messages_waiting WHERE account = ? AND mailbox = ? AND has_body = 0 AND size < ?" + (filedOnly ? " AND filed = 1" : "")
                    + " ORDER BY date DESC LIMIT ?", [account, mailbox, smallerThan, limit])
    }

    /// The folders whose old mail is brought in: the ones mail is kept in.
    public static let oldRoles = ["inbox", "sent", "archive", "all"]

    /// How much mail is here, how far back it goes, and how many mails still wait for their text. A mail that
    /// sits in two folders (Gmail's All Mail) counts once.
    public func held(smallerThan: Int) -> (mails: Int, oldest: Date?, noText: Int) {
        lock.lock(); defer { lock.unlock() }
        var mails = 0
        var oldest: Double?
        // Each part is asked of one index alone: this is asked while a great deal of mail comes in.
        let kept = [("messages", "role = 'inbox'"), ("messages", "role = 'sent'"), ("messages", "role = 'archive'"),
                    ("messages INDEXED BY messages_filed", "role = 'all' AND filed = 1")]
        for (from, of) in kept {
            let count = queryRows("SELECT COUNT(*) FROM \(from) WHERE \(of)", []).first.map { Int(int($0[0])) } ?? 0
            guard count > 0, let first = queryRows("SELECT date FROM \(from) WHERE \(of) ORDER BY date LIMIT 1", []).first else { continue }
            mails += count
            oldest = min(oldest ?? .infinity, real(first[0]))
        }
        let noText = queryRows("""
            SELECT COUNT(*) FROM messages INDEXED BY messages_waiting
            WHERE has_body = 0 AND size < ? AND (role IN ('inbox', 'sent', 'archive') OR (role = 'all' AND filed = 1))
            """, [smallerThan]).first.map { Int(int($0[0])) } ?? 0
        return (mails, oldest.map { Date(timeIntervalSince1970: $0) }, noText)
    }

    // MARK: Lists

    private static let columns = """
        id, account, mailbox, role, uid, message_id, in_reply_to, refs, thread, subject, from_name, from_addr, to_json, cc_json, reply_to, date, size,
        flags, seen, flagged, answered, draft, attach, snippet, kind, asks, mine, code, link, headers, has_body
        """

    private func row(_ r: [Any?]) -> MailRow {
        MailRow(id: int(r[0]), account: text(r[1]), mailbox: text(r[2]), role: text(r[3]), uid: UInt32(int(r[4])), messageID: text(r[5]),
                inReplyTo: text(r[6]), references: text(r[7]).split(separator: " ").map(String.init), thread: text(r[8]), subject: text(r[9]),
                from: MailPerson(name: text(r[10]), address: text(r[11])), to: people(text(r[12])), cc: people(text(r[13])), replyTo: text(r[14]),
                date: Date(timeIntervalSince1970: real(r[15])), size: Int(int(r[16])), flags: text(r[17]).split(separator: " ").map(String.init),
                seen: int(r[18]) != 0, flagged: int(r[19]) != 0, answered: int(r[20]) != 0, draft: int(r[21]) != 0, hasAttachments: int(r[22]) != 0,
                snippet: text(r[23]), kind: text(r[24]), asks: int(r[25]) != 0, mine: int(r[26]) != 0, code: text(r[27]), link: text(r[28]),
                headers: (try? JSONDecoder().decode([String: String].self, from: Data(text(r[29]).utf8))) ?? [:], hasBody: int(r[30]) != 0)
    }

    private func rows(_ tail: String, _ args: [Any]) -> [MailRow] {
        queryRows("SELECT \(Self.columns) FROM messages \(tail)", args).map(row)
    }

    public func message(id: Int64) -> MailRow? {
        lock.lock(); defer { lock.unlock() }
        return rows("WHERE id = ?", [id]).first
    }

    public func message(account: String, mailbox: String, uid: UInt32) -> MailRow? {
        lock.lock(); defer { lock.unlock() }
        return rows("WHERE account = ? AND mailbox = ? AND uid = ?", [account, mailbox, Int64(uid)]).first
    }

    /// Every mail of a conversation, oldest first. A mail that sits in two folders (Gmail's All Mail) shows once.
    public func messages(thread: String, account: String, withTrash: Bool = false) -> [MailRow] {
        lock.lock(); defer { lock.unlock() }
        let all = rows("WHERE account = ? AND thread = ? ORDER BY date, id", [account, thread])
        let order = ["inbox": 0, "sent": 1, "drafts": 2, "": 3, "archive": 4, "all": 5, "flagged": 6, "junk": 7, "trash": 8]
        var best: [String: MailRow] = [:]
        var keys: [String] = []
        for mail in all where withTrash || (mail.role != "trash" && mail.role != "junk") {
            let key = mail.messageID.isEmpty ? "row-\(mail.id)" : mail.messageID
            if let had = best[key] {
                if (order[mail.role] ?? 3) < (order[had.role] ?? 3) { best[key] = mail }
            } else {
                best[key] = mail
                keys.append(key)
            }
        }
        return keys.compactMap { best[$0] }
    }

    /// The copies of one mail in other folders (the same Message-ID), so an action can reach each of them.
    public func copies(of mail: MailRow) -> [MailRow] {
        lock.lock(); defer { lock.unlock() }
        guard !mail.messageID.isEmpty else { return [mail] }
        return rows("WHERE account = ? AND message_id = ?", [mail.account, mail.messageID])
    }

    /// What a list holds. Conversations that are held back (filed a moment ago, and Undo can still bring them back)
    /// are in no list and no count.
    private func scope(_ query: MailListQuery, now: Double) -> (sql: String, args: [Any]) {
        let (sql, args) = wholeScope(query, now: now)
        return (notHeld(sql), args)
    }

    private func notHeld(_ sql: String) -> String {
        holding ? "(\(sql)) AND NOT EXISTS (SELECT 1 FROM held h WHERE h.account = m.account AND h.thread = m.thread)" : sql
    }

    /// Archived mail lies in two kinds of folders. Under All Mail, mail that is still in the inbox, that you sent
    /// or are still writing is not "archived": see `keepFiled`. (This only picks what a list shows. It trusts nothing.)
    private static let archivedInAll = "m.role = 'all' AND m.filed = 1"

    /// The same list as `scope`, cut into parts that each lie in the order the mail came. Together they are the list.
    private func scopeParts(_ query: MailListQuery, now: Double) -> [(from: String, sql: String, args: [Any])] {
        if case .mailbox = query {
            let (sql, args) = scope(query, now: now)
            return [("messages m INDEXED BY messages_box_date", sql, args)]
        }
        guard case .role("archive", let account) = query else {
            let (sql, args) = scope(query, now: now)
            return [("messages m", sql, args)]
        }
        let of = account.map { (" AND m.account = ?", [$0 as Any]) } ?? ("", [])
        return [("messages m", notHeld("m.role = 'archive'" + of.0), of.1),
                ("messages m INDEXED BY messages_filed", notHeld(Self.archivedInAll + of.0), of.1)]
    }

    private func wholeScope(_ query: MailListQuery, now: Double) -> (sql: String, args: [Any]) {
        // Every list is read often, and most of the time nothing is snoozed, nobody is refused and no group is
        // kept out of the inbox. Then nothing is asked about it, mail by mail.
        let notSnoozed = anySnoozed(now) ? "NOT EXISTS (SELECT 1 FROM snoozes s WHERE s.account = m.account AND s.thread = m.thread AND s.until > \(now))" : "1"
        let notRefused = queryRows("SELECT 1 FROM senders WHERE verdict = 'no' LIMIT 1", []).isEmpty ? "1"
            : "m.from_addr NOT IN (SELECT address FROM senders WHERE verdict = 'no')"
        func ofAccount(_ account: String?) -> (String, [Any]) { account.map { (" AND m.account = ?", [$0 as Any]) } ?? ("", []) }
        // Groups you keep out of the inbox: your own, and the sorts of mail ("kind:receipt") you filed away.
        let notKeptOut = queryRows("SELECT 1 FROM group_out LIMIT 1", []).isEmpty ? "1"
            : "m.id NOT IN (SELECT gm.message FROM group_mail gm JOIN group_out o ON o.grp = gm.grp) "
            + "AND ('kind:' || m.kind) NOT IN (SELECT grp FROM group_out)"
        switch query {
        case .inbox(let account):
            let (sql, args) = ofAccount(account)
            return ("m.role = 'inbox' AND \(notSnoozed) AND \(notRefused) AND \(notKeptOut)" + sql, args)
        case .group(let id):
            return ("m.role = 'inbox' AND \(notSnoozed) AND \(notRefused) AND m.id IN (SELECT message FROM group_mail WHERE grp = ?)", [id])
        case .kind(let kind, let account):
            let (sql, args) = ofAccount(account)
            return ("m.role = 'inbox' AND m.kind = ? AND \(notSnoozed) AND \(notRefused)" + sql, [kind] + args)
        case .role(let role, let account):
            let (sql, args) = ofAccount(account)
            // Gmail keeps archived mail in All Mail; mail still in the inbox is not "archived".
            if role == "archive" { return ("(m.role = 'archive' OR (\(Self.archivedInAll)))" + sql, args) }
            return ("m.role = ?" + sql, [role] + args)
        case .mailbox(let account, let path):
            return ("m.account = ? AND m.mailbox = ?", [account, path])
        case .needsReply:
            return ("""
            m.role = 'inbox' AND m.mine = 0 AND m.kind = 'person' AND m.asks = 1 AND m.answered = 0 AND (m.direct = 1 OR m.judged > 0) AND m.date > \(now - 30 * 86400)
            AND \(notSnoozed) AND \(notRefused)
            AND m.date >= (SELECT MAX(x.date) FROM messages x WHERE x.account = m.account AND x.thread = m.thread AND x.role IN ('inbox', 'sent', 'archive', 'all'))
            """, [])
        case .waiting(let olderThan):
            return ("""
            m.role = 'sent' AND m.asks = 1 AND m.date < \(now - olderThan) AND m.date > \(now - 45 * 86400)
            AND m.date >= (SELECT MAX(x.date) FROM messages x WHERE x.account = m.account AND x.thread = m.thread AND x.role IN ('inbox', 'sent', 'archive', 'all'))
            """, [])
        case .snoozed:
            // From the few snoozes to their mail, not from all the mail to the snoozes.
            return ("""
            m.account IN (SELECT s.account FROM snoozes s WHERE s.until > \(now)) AND m.thread IN (SELECT s.thread FROM snoozes s WHERE s.until > \(now))
            AND EXISTS (SELECT 1 FROM snoozes s WHERE s.account = m.account AND s.thread = m.thread AND s.until > \(now)) AND m.role IN ('inbox', 'archive', 'all')
            """, [])
        case .flagged:
            return ("m.flagged = 1 AND m.role NOT IN ('trash', 'junk')", [])
        case .screener:
            return ("""
            m.role = 'inbox' AND m.mine = 0 AND m.kind = 'person' AND m.date > \(now - 14 * 86400)
            AND m.from_addr NOT IN (SELECT address FROM senders WHERE verdict != '')
            AND m.from_addr NOT IN (SELECT address FROM people WHERE written > 0)
            AND NOT EXISTS (SELECT 1 FROM messages o WHERE o.from_addr = m.from_addr AND o.date < m.date - 14 * 86400)
            """, [])
        case .screenedOut:
            return ("m.role = 'inbox' AND m.from_addr IN (SELECT address FROM senders WHERE verdict = 'no')", [])
        case .search(let typed):
            let asked = Self.search(typed)
            var sql = "m.role NOT IN ('trash', 'junk')" + asked.filters
            var all = asked.args
            if !asked.words.isEmpty {
                if hasWordSearch {
                    // Every word must be there. The last one may still be being typed, so it may be the start of a word.
                    let whole = asked.words.dropLast().map(Self.quoted)
                    let last = asked.words.last.map { Self.quoted($0) + "*" } ?? ""
                    let (part, args) = wordMatch((whole + [last]).joined(separator: " AND "))
                    sql += part
                    all += args
                } else {
                    for word in asked.words {
                        sql += " AND (m.subject LIKE ? OR m.from_name LIKE ? OR m.from_addr LIKE ? OR m.snippet LIKE ?)"
                        all += Array(repeating: "%" + word + "%" as Any, count: 4)
                    }
                }
            }
            return (sql, all)
        case .find(let plan):
            var (sql, all) = findScope(plan)
            let words = plan.words.map(Self.clean).filter { !$0.isEmpty }
            if !words.isEmpty {
                if hasWordSearch {
                    let (part, args) = wordMatch(words.map(Self.quoted).joined(separator: " AND "))
                    sql += part
                    all += args
                } else {
                    for word in words {
                        sql += " AND (m.subject LIKE ? OR m.snippet LIKE ?)"
                        all += Array(repeating: "%" + word + "%" as Any, count: 2)
                    }
                }
            }
            return (sql, all)
        case .findClose(let plan):
            // Mail that says it another way: one of the plan's other words or phrases, inside the same sender, time and marks.
            let phrases: [String] = plan.also.map { phrase in
                let words = phrase.split(separator: " ").map { Self.clean(String($0)) }.filter { !$0.isEmpty }
                return words.count > 1 ? "(" + words.map(Self.quoted).joined(separator: " AND ") + ")" : words.map(Self.quoted).joined()
            }.filter { !$0.isEmpty }
            guard hasWordSearch, !phrases.isEmpty else { return ("0", []) }
            var (sql, all) = findScope(plan)
            let (part, args) = wordMatch(phrases.joined(separator: " OR "))
            sql += part
            all += args
            return (sql, all)
        case .site(let site):
            let name = site.lowercased()
            return ("m.role NOT IN ('trash', 'junk', 'sent', 'drafts') AND (m.from_addr LIKE ? OR m.from_addr LIKE ?)", ["%@" + name, "%." + name])
        }
    }

    /// What a plan asks for besides its words: who, when, and the marks.
    private func findScope(_ plan: MailFindPlan) -> (String, [Any]) {
        var sql = "m.role NOT IN ('trash', 'junk')"
        var all: [Any] = []
        for name in plan.who {
            sql += " AND (m.from_addr LIKE ? OR m.from_name LIKE ?)"
            all += Array(repeating: "%" + name + "%" as Any, count: 2)
        }
        for name in plan.to {
            sql += " AND (m.to_json LIKE ? OR m.cc_json LIKE ?)"
            all += Array(repeating: "%" + name + "%" as Any, count: 2)
        }
        if plan.mine { sql += " AND m.mine = 1" }
        if let after = plan.after { sql += " AND m.date >= ?"; all.append(after.timeIntervalSince1970) }
        if let before = plan.before { sql += " AND m.date < ?"; all.append(before.timeIntervalSince1970) }
        if plan.unread { sql += " AND m.seen = 0" }
        if plan.files { sql += " AND m.attach = 1" }
        if plan.flagged { sql += " AND m.flagged = 1" }
        if !plan.kind.isEmpty { sql += " AND m.kind = ?"; all.append(plan.kind) }
        return (sql, all)
    }

    /// The piece of a list's rule that asks the word search. A word is looked for as it is written, and in its other
    /// forms where the second index knows them.
    private func wordMatch(_ match: String) -> (String, [Any]) {
        if hasStemSearch {
            return (" AND m.id IN (SELECT rowid FROM mail_words WHERE mail_words MATCH ? UNION SELECT rowid FROM mail_stems WHERE mail_stems MATCH ?)", [match, match])
        }
        return (" AND m.id IN (SELECT rowid FROM mail_words WHERE mail_words MATCH ?)", [match])
    }

    static func quoted(_ word: String) -> String { "\"" + word.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    /// A word as the word search can take it: letters, digits, and what holds an address or a number together.
    static func clean(_ word: String) -> String {
        String(word.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "@" || $0 == "." || $0 == "-" || $0 == "_" })
    }

    /// Takes what was typed apart: the words, and the search's own short forms. "from:ana", "to:", "subject:",
    /// "has:attachment", "is:unread", "is:flagged" narrow a search down; they are a way of writing, not words Kea knows.
    static func search(_ typed: String) -> (words: [String], filters: String, args: [Any], marks: [String]) {
        var words: [String] = []
        var filters = ""
        var args: [Any] = []
        var marks: [String] = []
        for word in typed.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init) {
            let lower = word.lowercased()
            let before = filters
            if lower == "has:attachment" || lower == "has:file" { filters += " AND m.attach = 1" }
            else if lower == "is:unread" { filters += " AND m.seen = 0" }
            else if lower == "is:read" { filters += " AND m.seen = 1" }
            else if lower == "is:flagged" || lower == "is:starred" { filters += " AND m.flagged = 1" }
            else if lower.hasPrefix("from:"), word.count > 5 {
                filters += " AND (m.from_addr LIKE ? OR m.from_name LIKE ?)"
                args += Array(repeating: "%" + word.dropFirst(5) + "%" as Any, count: 2)
            } else if lower.hasPrefix("to:"), word.count > 3 {
                filters += " AND (m.to_json LIKE ? OR m.cc_json LIKE ?)"
                args += Array(repeating: "%" + word.dropFirst(3) + "%" as Any, count: 2)
            } else if lower.hasPrefix("subject:"), word.count > 8 {
                filters += " AND m.subject LIKE ?"
                args.append("%" + word.dropFirst(8) + "%")
            }
            if filters != before { marks.append(word); continue }
            let clean = Self.clean(word)
            if !clean.isEmpty { words.append(clean) }
        }
        return (words, filters, args, marks)
    }

    /// The plain words of what was typed, without the search's own short forms.
    public static func searchWords(_ typed: String) -> [String] { search(typed).words }

    /// True when the typed text uses the search's own short forms ("from:", "is:unread"). Such a search says what
    /// it wants exactly, and no model reads it.
    public static func usesShortForms(_ typed: String) -> Bool { !search(typed).marks.isEmpty }

    /// When no mail holds every typed word: the same search with fewer words. Words no mail holds go first (they can
    /// never be found), then the commonest word in this mailbox, one at a time, until some mail fits. So the rare
    /// words, which say what is wanted, are the ones that stay; which words are common is counted in the person's own
    /// mail, not kept in a list. Nil when there is nothing to leave out, or nothing fits even then.
    public func relaxed(_ typed: String) -> (search: String, left: [String])? {
        lock.lock(); defer { lock.unlock() }
        let asked = Self.search(typed)
        guard hasWordSearch, asked.words.count >= 2 else { return nil }
        func holders(_ word: String) -> Int {
            let (part, args) = wordMatch(Self.quoted(word))
            return queryRows("SELECT COUNT(*) FROM messages m WHERE m.role NOT IN ('trash', 'junk')" + part, args).first.map { Int(int($0[0])) } ?? 0
        }
        var kept = asked.words.map { (word: $0, holders: holders($0)) }
        var left = kept.filter { $0.holders == 0 }.map(\.word)
        kept.removeAll { $0.holders == 0 }
        func attempt() -> String { (kept.map(\.word) + asked.marks).joined(separator: " ") }
        func fits() -> Bool {
            let (rule, args) = scope(.search(attempt()), now: Date().timeIntervalSince1970)
            return !queryRows("SELECT 1 FROM messages m WHERE \(rule) LIMIT 1", args).isEmpty
        }
        // Mail with every word is there: nothing is to be left out.
        if left.isEmpty, fits() { return nil }
        while !kept.isEmpty {
            if !left.isEmpty, fits() { return (attempt(), left) }
            guard kept.count > 1, let commonest = kept.indices.max(by: { kept[$0].holders < kept[$1].holders }) else { break }
            left.append(kept.remove(at: commonest).word)
        }
        return nil
    }

    // MARK: Words in any form

    private func saveWords(id: Int64, subject: String, people: String, body: String) {
        guard hasWordSearch else { return }
        run("DELETE FROM mail_words WHERE rowid = ?", [id])
        run("INSERT INTO mail_words (rowid, subject, people, body) VALUES (?, ?, ?, ?)", [id, subject, people, body])
        guard hasStemSearch else { return }
        run("DELETE FROM mail_stems WHERE rowid = ?", [id])
        run("INSERT INTO mail_stems (rowid, subject, people, body) VALUES (?, ?, ?, ?)", [id, subject, people, body])
    }

    private func dropWords(id: Int64) {
        if hasWordSearch { run("DELETE FROM mail_words WHERE rowid = ?", [id]) }
        if hasStemSearch { run("DELETE FROM mail_stems WHERE rowid = ?", [id]) }
    }

    /// For tests: the second index as it is on a Mac whose mail was saved before it was there.
    func emptyStemsForTests() {
        lock.lock(); defer { lock.unlock() }
        run("DELETE FROM mail_stems WHERE rowid IN (SELECT rowid FROM mail_words)", [])
    }

    /// For tests: one mail goes, as when it is deleted for good.
    func dropForTests(id: Int64) {
        lock.lock(); defer { lock.unlock() }
        guard let row = queryRows("SELECT account FROM messages WHERE id = ?", [id]).first else { return }
        dropMessage(id: id, account: text(row[0]))
    }

    /// Reads mail that is not in the second index yet into it, a handful at a time: mail saved before that index was
    /// there. Call it again until it says false. Between calls other work gets its turn.
    /// - Returns: true when there may be more to read.
    @discardableResult
    public func fillStems(limit: Int = 200) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard hasStemSearch else { return false }
        run("""
        INSERT INTO mail_stems (rowid, subject, people, body)
        SELECT rowid, subject, people, body FROM mail_words WHERE rowid NOT IN (SELECT rowid FROM mail_stems) LIMIT ?
        """, [limit])
        return sqlite3_changes(db) > 0
    }

    /// The conversations of a list, newest first.
    /// - Parameter accounts: only mail of these accounts (for a reader who may not see the others). Nil for all.
    public func threads(_ query: MailListQuery, limit: Int = 200, offset: Int = 0, now: Date = Date(), accounts: [String]? = nil) -> [MailThreadRow] {
        lock.lock(); defer { lock.unlock() }
        let stamp = now.timeIntervalSince1970
        if case .snoozed = query, !anySnoozed(stamp) { return [] }
        if let accounts, accounts.isEmpty { return [] }
        var (where_, args) = scope(query, now: stamp)
        if let accounts {
            where_ = "(\(where_)) AND m.account IN (\(accounts.map { _ in "?" }.joined(separator: ", ")))"
            args += accounts as [Any]
        }
        let columns = Self.columns.split(separator: ",").map { "m." + $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: ", ")
        let picked = """
            SELECT \(columns), t.total, t.unread, t.flagged, t.attach,
                (SELECT until FROM snoozes s WHERE s.account = m.account AND s.thread = m.thread)
            """
        let sums = "m.account AS account, m.thread AS thread, MAX(m.date) AS latest, COUNT(*) AS total, SUM(m.seen = 0) AS unread, MAX(m.flagged) AS flagged, MAX(m.attach) AS attach"
        func read(_ rows: [[Any?]]) -> [MailThreadRow] {
            var seen = Set<String>()
            var out: [MailThreadRow] = []
            for r in rows {
                let mail = row(Array(r[0..<31]))
                guard seen.insert(mail.account + "\u{1}" + mail.thread).inserted else { continue }
                let until = r[35].map { real($0) } ?? 0
                out.append(MailThreadRow(latest: mail, count: Int(int(r[31])), unread: Int(int(r[32])), flagged: int(r[33]) != 0,
                                         hasAttachments: int(r[34]) != 0, snoozedUntil: until > stamp ? Date(timeIntervalSince1970: until) : nil))
            }
            return out
        }

        // A list shows its newest conversations, and a folder can hold all the mail there ever was. So only the
        // newest mail is read: as much of it as fills the list. The conversations it belongs to are then counted
        // whole, each found by its own name.
        if Self.listsByDate(query), accounts == nil {
            let parts = scopeParts(query, now: stamp)
            let wanted = limit + offset
            var take = max(2000, wanted * 5)
            while take <= 2_000_000 {
                let newest = parts.map { "SELECT * FROM (SELECT m.account AS account, m.thread AS thread, m.date AS date FROM \($0.from) WHERE \($0.sql) ORDER BY m.date DESC LIMIT \(take))" }
                    .joined(separator: " UNION ALL ")
                let with = """
                    WITH newest AS MATERIALIZED (\(newest)),
                    top AS MATERIALIZED (SELECT account, thread FROM newest GROUP BY account, thread ORDER BY MAX(date) DESC LIMIT \(wanted)),
                    t AS MATERIALIZED (SELECT \(sums) FROM top CROSS JOIN messages m ON m.account = top.account AND m.thread = top.thread
                        WHERE \(where_) GROUP BY m.account, m.thread)
                    """
                let rows = queryRows("""
                    \(with) \(picked), (SELECT COUNT(*) FROM newest), (SELECT COUNT(*) FROM top)
                    FROM t CROSS JOIN messages m ON m.account = t.account AND m.thread = t.thread AND m.date = t.latest
                    WHERE \(where_) ORDER BY t.latest DESC, m.id DESC LIMIT ? OFFSET ?
                    """, parts.flatMap(\.args) + args + args + [limit, offset])
                let out = read(rows)
                if out.count >= limit { return out }
                // Fewer than asked for. That is the whole list, unless more mail lies behind what was read.
                let counts = rows.first.map { (read: int($0[36]), found: int($0[37])) }
                    ?? queryRows("\(with) SELECT (SELECT COUNT(*) FROM newest), (SELECT COUNT(*) FROM top)", parts.flatMap(\.args) + args).first.map { (read: int($0[0]), found: int($0[1])) }
                guard let counts, counts.read >= take, counts.found < wanted else { return out }
                take *= 4
            }
        }
        return read(queryRows("""
            \(picked) FROM messages m JOIN (SELECT \(sums) FROM messages m WHERE \(where_) GROUP BY m.account, m.thread) t
                ON m.account = t.account AND m.thread = t.thread AND m.date = t.latest
            WHERE \(where_) ORDER BY t.latest DESC, m.id DESC LIMIT ? OFFSET ?
            """, args + args + [limit, offset]))
    }

    private func anySnoozed(_ now: Double) -> Bool {
        !queryRows("SELECT 1 FROM snoozes WHERE until > ? LIMIT 1", [now]).isEmpty
    }

    /// Lists whose mail is in the order it came, so their top can be read without reading all of them.
    private static func listsByDate(_ query: MailListQuery) -> Bool {
        switch query {
        case .inbox, .group, .kind, .role, .mailbox: true
        default: false
        }
    }

    /// How many conversations a list holds (for the small numbers beside the lists).
    public func count(_ query: MailListQuery, unreadOnly: Bool = false, now: Date = Date()) -> Int {
        lock.lock(); defer { lock.unlock() }
        if case .snoozed = query, !anySnoozed(now.timeIntervalSince1970) { return 0 }
        let (where_, args) = scope(query, now: now.timeIntervalSince1970)
        // Counted without putting the mail in the order of its conversations first: so the few unread mails of
        // a full folder are found by themselves, and the rest of the folder is not read.
        let sql = "SELECT COUNT(DISTINCT m.account || char(1) || m.thread) FROM messages m WHERE \(where_)\(unreadOnly ? " AND m.seen = 0" : "")"
        return queryRows(sql, args).first.map { Int(int($0[0])) } ?? 0
    }

    /// How many inbox conversations hold unread mail, for each account that has any.
    public func unreadInboxes(now: Date = Date()) -> [String: Int] {
        lock.lock(); defer { lock.unlock() }
        let (where_, args) = scope(.inbox(account: nil), now: now.timeIntervalSince1970)
        var out: [String: Int] = [:]
        for r in queryRows("SELECT m.account, COUNT(DISTINCT m.thread) FROM messages m WHERE \(where_) AND m.seen = 0 GROUP BY m.account", args) {
            out[text(r[0])] = Int(int(r[1]))
        }
        return out
    }

    /// Mail with a sign-in code or link that came in a moment ago, newest first.
    public func recentSigns(since: Date) -> [MailRow] {
        lock.lock(); defer { lock.unlock() }
        return rows("WHERE role = 'inbox' AND (code != '' OR link != '') AND date > ? ORDER BY date DESC LIMIT 20", [since.timeIntervalSince1970])
    }

    /// The newest mail of all inboxes (for the sidebar's Mail section and new-mail notices).
    /// - Parameter accounts: only mail of these accounts. Nil for all.
    public func newest(limit: Int, unreadOnly: Bool = false, accounts: [String]? = nil) -> [MailRow] {
        lock.lock(); defer { lock.unlock() }
        if let accounts, accounts.isEmpty { return [] }
        let only = accounts.map { "AND account IN (\($0.map { _ in "?" }.joined(separator: ", "))) " } ?? ""
        return rows("WHERE role = 'inbox' \(unreadOnly ? "AND seen = 0 " : "")\(only)AND from_addr NOT IN (SELECT address FROM senders WHERE verdict = 'no') ORDER BY date DESC LIMIT ?",
                    (accounts ?? []) as [Any] + [limit])
    }

    /// Unread inbox mail that came since a time, newest first: what the morning brief counts.
    public func unreadSince(_ date: Date, limit: Int = 200) -> [MailRow] {
        lock.lock(); defer { lock.unlock() }
        return rows("WHERE role = 'inbox' AND seen = 0 AND mine = 0 AND date >= ? AND from_addr NOT IN (SELECT address FROM senders WHERE verdict = 'no') ORDER BY date DESC LIMIT ?",
                    [date.timeIntervalSince1970, limit])
    }

    /// How many snoozed conversations come back in a stretch of time.
    public func snoozesEnding(from: Date, to: Date) -> Int {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT COUNT(*) FROM snoozes WHERE until > ? AND until <= ?", [from.timeIntervalSince1970, to.timeIntervalSince1970])
            .first.map { Int(int($0[0])) } ?? 0
    }

    /// Mail you sent, newest first: what "write like me" learns from.
    public func sent(account: String?, limit: Int) -> [MailRow] {
        lock.lock(); defer { lock.unlock() }
        if let account { return rows("WHERE role = 'sent' AND account = ? AND has_body = 1 ORDER BY date DESC LIMIT ?", [account, limit]) }
        return rows("WHERE role = 'sent' AND has_body = 1 ORDER BY date DESC LIMIT ?", [limit])
    }

    // MARK: Questions about your mail

    /// Mail whose text is here but whose meaning is not made yet, newest first: its subject and how it starts.
    /// - Parameter since: only mail that came after this (on battery, old mail waits).
    public func withoutMeaning(limit: Int, since: Date? = nil) -> [(id: Int64, subject: String, text: String)] {
        lock.lock(); defer { lock.unlock() }
        let body = hasWordSearch ? "COALESCE((SELECT substr(w.body, 1, 900) FROM mail_words w WHERE w.rowid = m.id), m.snippet)" : "m.snippet"
        return queryRows("""
        SELECT m.id, m.subject, \(body) FROM messages m
        WHERE m.has_body = 1 AND m.meant = 0 AND m.role NOT IN ('trash', 'junk', 'drafts') AND m.date > ?
        ORDER BY m.date DESC LIMIT ?
        """, [since?.timeIntervalSince1970 ?? -Double.greatestFiniteMagnitude, limit]).map { (int($0[0]), text($0[1]), text($0[2])) }
    }

    public func saveMeaning(_ vectors: [(id: Int64, vector: Data)]) {
        guard !vectors.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        for item in vectors {
            run("INSERT OR REPLACE INTO mail_meaning (id, vec) VALUES (?, ?)", [item.id, item.vector])
            run("UPDATE messages SET meant = 1 WHERE id = ?", [item.id])
        }
        exec("COMMIT")
    }

    /// How far the reading for questions has come: mails with a meaning, and mails that can have one.
    public func meaningProgress() -> (done: Int, all: Int) {
        lock.lock(); defer { lock.unlock() }
        let all = queryRows("SELECT COUNT(*) FROM messages WHERE has_body = 1 AND role NOT IN ('trash', 'junk', 'drafts')", []).first.map { Int(int($0[0])) } ?? 0
        let left = queryRows("SELECT COUNT(*) FROM messages WHERE has_body = 1 AND meant = 0 AND role NOT IN ('trash', 'junk', 'drafts')", []).first.map { Int(int($0[0])) } ?? 0
        return (max(0, all - left), all)
    }

    /// The addresses a name in a question stands for: senders with it in their name or address, and people whose
    /// mails carry it again and again (a company that is only named in a signature).
    /// Of a model's other ways to say something, those that tell mail apart in this mailbox: some mail has it, and
    /// not more than a fifth of all mail. A word most mail has ("mail", "regards") says nothing about one of them.
    public func telling(_ phrases: [String]) -> [String] {
        let most = max(10, count(.find(MailFindPlan())) / 5)
        return phrases.filter { phrase in
            let has = count(.findClose(MailFindPlan(also: [phrase])))
            return has > 0 && has <= most
        }
    }

    /// A word this mailbox knows as somebody's name more than as a word: it stands in who mail is from or to, and
    /// at least half as often there as in what the mail says. "lucia" is one, "mail" and "may" are not, though a
    /// sender is called Mail Delivery and another May.
    public func isName(_ word: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return knowsName(word)
    }

    /// `isName`, for callers that hold the lock already.
    private func knowsName(_ word: String) -> Bool {
        let wanted = String(word.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        guard wanted.count >= 3, wanted == word.lowercased() else { return false }
        guard hasWordSearch else { return false }
        func count(_ columns: String) -> Int {
            queryRows("SELECT COUNT(*) FROM mail_words WHERE mail_words MATCH ?", [columns + " : \"" + wanted + "\""]).first.map { Int(int($0[0])) } ?? 0
        }
        let asName = count("people")
        guard asName > 0, !senders(named: wanted).isEmpty else { return false }
        return asName * 2 >= count("{subject body}")
    }

    private func senders(named name: String) -> [String] {
        let wanted = name.lowercased().filter { $0 != "%" && $0 != "_" && $0 != "\"" }.trimmingCharacters(in: .whitespaces)
        guard wanted.count >= 2 else { return [] }
        let parts = wanted.split(separator: " ").map(String.init)
        var sql = "SELECT from_addr, COUNT(*) FROM messages WHERE mine = 0 AND from_addr != '' AND ("
        var args: [Any] = []
        if parts.count > 1 {
            // Every part in the name ("jon park"), or the parts in a row in the address ("jon.park@").
            let everyPart: String = parts.map { _ in "from_name LIKE ?" }.joined(separator: " AND ")
            sql += "(\(everyPart)) OR from_addr LIKE ?"
            for part in parts { args.append("%\(part)%") }
            let inARow: String = parts.joined(separator: "%")
            args.append("%\(inARow)%@%")
        } else if wanted.count <= 3 {
            // A short name only as a whole word, or as a part of the address between dots: "hp" is not "stephen".
            sql += "from_name LIKE ? OR from_name LIKE ? OR from_name LIKE ? OR from_name LIKE ? OR from_addr LIKE ? OR from_addr LIKE ? OR from_addr LIKE ?"
            args += [wanted, wanted + " %", "% " + wanted, "% " + wanted + " %", "%@" + wanted + ".%", "%." + wanted + ".%", wanted + "@%"]
        } else {
            sql += "from_name LIKE ? OR from_addr LIKE ?"
            args += ["%\(wanted)%", "%\(wanted)%"]
        }
        sql += ") GROUP BY from_addr ORDER BY COUNT(*) DESC LIMIT 200"
        var out = queryRows(sql, args).map { text($0[0]) }
        // In signatures: people who are not found by name, but most of whose mails say the word.
        if hasWordSearch, out.count < 200, wanted.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == " " }) {
            let said = queryRows("""
            SELECT m.from_addr, COUNT(*) FROM messages m WHERE m.mine = 0 AND m.from_addr != ''
            AND m.id IN (SELECT rowid FROM mail_words WHERE mail_words MATCH ?) GROUP BY m.from_addr HAVING COUNT(*) >= 2 ORDER BY COUNT(*) DESC LIMIT 60
            """, ["body : \"" + wanted + "\""])
            for row in said where !out.contains(text(row[0])) {
                let total = queryRows("SELECT COUNT(*) FROM messages WHERE mine = 0 AND has_body = 1 AND from_addr = ?", [text(row[0])]).first.map { int($0[0]) } ?? 0
                if total > 0, Double(int(row[1])) / Double(total) >= 0.6 { out.append(text(row[0])) }
            }
        }
        return out
    }

    /// The mails that best fit a question: by who wrote them and when, by its words, and by its meaning.
    /// - Parameter meaning: the question's own meaning, when the Mac can make one.
    public func ask(_ plan: MailAskPlan, meaning: Data? = nil, limit: Int = 40) -> MailAskFound {
        lock.lock(); defer { lock.unlock() }
        var found = MailAskFound()
        var words = plan.words
        var senders: [String] = []
        for name in plan.who {
            let matched = self.senders(named: name)
            if !matched.isEmpty {
                found.who.append(name)
                senders += matched.filter { !senders.contains($0) }
                continue
            }
            // Nobody by the whole of it. In "the bank" or "my landlord", the word this mailbox knows as a name
            // stands for it. What is left is a word to look for.
            for part in name.split(separator: " ").map(String.init) {
                let known = name.contains(" ") && knowsName(part) ? self.senders(named: part) : []
                if known.isEmpty {
                    if !words.contains(part) { words.append(part) }
                } else {
                    found.who.append(part)
                    senders += known.filter { !senders.contains($0) }
                }
            }
        }
        senders = Array(senders.prefix(300))
        found.senders = senders
        found.words = words

        var scope = "m.role NOT IN ('trash', 'junk', 'drafts')"
        var args: [Any] = []
        if !senders.isEmpty {
            let marks = senders.map { _ in "?" }.joined(separator: ",")
            if plan.mine {
                // What you wrote to them counts too.
                let to = senders.prefix(12)
                let toThem: String = to.map { _ in "m.to_json LIKE ?" }.joined(separator: " OR ")
                scope += " AND (m.from_addr IN (\(marks)) OR (m.mine = 1 AND (\(toThem))))"
                for sender in senders { args.append(sender) }
                for address in to { args.append("%\(address)%") }
            } else {
                scope += " AND m.from_addr IN (\(marks))"
                args += senders.map { $0 as Any }
            }
        }
        if let after = plan.after { scope += " AND m.date >= ?"; args.append(after.timeIntervalSince1970) }
        if let before = plan.before { scope += " AND m.date < ?"; args.append(before.timeIntervalSince1970) }
        found.inReach = queryRows("SELECT COUNT(*) FROM messages m WHERE \(scope)", args).first.map { Int(int($0[0])) } ?? 0
        guard found.inReach > 0 else { return found }

        // Each way of looking gives a list, the best first. A mail high on several lists wins.
        var score: [Int64: Double] = [:]
        func add(_ ids: [Int64], weight: Double) {
            for (rank, id) in ids.enumerated() { score[id, default: 0] += weight / Double(60 + rank) }
        }
        var byWords: [Int64] = []
        if !words.isEmpty {
            if hasWordSearch {
                let match = words.map { word -> String in
                    let quoted = "\"" + word.replacingOccurrences(of: "\"", with: "") + "\""
                    // The start of a longer word also finds "invoices" for "invoice".
                    return word.count >= 4 && !word.contains(" ") ? quoted + "*" : quoted
                }.joined(separator: " OR ")
                byWords = queryRows("""
                SELECT m.id FROM mail_words JOIN messages m ON m.id = mail_words.rowid
                WHERE mail_words MATCH ? AND \(scope) ORDER BY bm25(mail_words, 5.0, 2.0, 1.0) LIMIT 150
                """, [match] + args).map { int($0[0]) }
            } else {
                let like = words.map { _ in "(m.subject LIKE ? OR m.snippet LIKE ?)" }.joined(separator: " OR ")
                var likeArgs: [Any] = args
                for word in words { likeArgs.append("%\(word)%"); likeArgs.append("%\(word)%") }
                byWords = queryRows("SELECT m.id FROM messages m WHERE \(scope) AND (\(like)) ORDER BY m.date DESC LIMIT 150", likeArgs).map { int($0[0]) }
            }
            add(byWords, weight: 1)
        }
        if let meaning {
            var near: [(id: Int64, like: Double)] = []
            for row in queryRows("SELECT v.id, v.vec FROM mail_meaning v JOIN messages m ON m.id = v.id WHERE \(scope)", args) {
                guard let vector = row[1] as? Data else { continue }
                let like = MailMeaning.likeness(meaning, vector)
                // Far-off mail is not brought in by its meaning alone.
                if like >= 0.3 { near.append((int(row[0]), like)) }
            }
            near.sort { $0.like > $1.like }
            add(near.prefix(80).map(\.id), weight: 0.7)
        }
        // With a name or a time and nothing else, the newest mail in reach is what was asked for.
        let narrowed = !senders.isEmpty || plan.after != nil || plan.before != nil
        if narrowed || words.isEmpty {
            let newest = queryRows("SELECT m.id FROM messages m WHERE \(scope) ORDER BY m.date DESC LIMIT 60", args).map { int($0[0]) }
            add(newest, weight: words.isEmpty ? 1 : 0.25)
        }
        let best = score.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.prefix(limit * 2).map(\.key)
        var seen = Set<String>()
        for id in best {
            guard let mail = rows("WHERE id = ?", [id]).first else { continue }
            // A mail that sits in two folders (Gmail's All Mail) is read once.
            guard seen.insert(mail.messageID.isEmpty ? "row-\(mail.id)" : mail.account + mail.messageID).inserted else { continue }
            found.mails.append(mail)
            if found.mails.count == limit { break }
        }
        return found
    }

    /// The text of a mail as kept for word search, or "" when its body is not here.
    public func words(of id: Int64, limit: Int = 200_000) -> String {
        guard hasWordSearch else { return "" }
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT substr(body, 1, ?) FROM mail_words WHERE rowid = ?", [limit, id]).first.map { text($0[0]) } ?? ""
    }

    // MARK: Groups

    /// Replaces what a group holds.
    public func setGroupMail(_ group: String, ids: [Int64]) {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        run("DELETE FROM group_mail WHERE grp = ?", [group])
        for id in ids { run("INSERT OR IGNORE INTO group_mail (grp, message) VALUES (?, ?)", [group, id]) }
        exec("COMMIT")
    }

    public func addGroupMail(_ group: String, ids: [Int64]) {
        guard !ids.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        for id in ids { run("INSERT OR IGNORE INTO group_mail (grp, message) VALUES (?, ?)", [group, id]) }
        exec("COMMIT")
    }

    public func removeGroup(_ group: String) {
        lock.lock(); defer { lock.unlock() }
        run("DELETE FROM group_mail WHERE grp = ?", [group])
        run("DELETE FROM group_out WHERE grp = ?", [group])
        run("DELETE FROM group_judged WHERE grp = ?", [group])
    }

    /// Inbox mail that the model was not asked about yet for this group, newest first. Only mail whose text is
    /// here: mail that still waits for its text must not hold up the mail behind it.
    public func unjudged(group: String, since: Date, limit: Int) -> [MailRow] {
        lock.lock(); defer { lock.unlock() }
        return rows("""
        WHERE role = 'inbox' AND mine = 0 AND date > ? AND (has_body = 1 OR snippet != '')
        AND id NOT IN (SELECT message FROM group_judged WHERE grp = ?)
        AND id NOT IN (SELECT message FROM group_mail WHERE grp = ?) ORDER BY date DESC LIMIT ?
        """, [since.timeIntervalSince1970, group, group, limit])
    }

    public func markJudged(_ group: String, ids: [Int64]) {
        lock.lock(); defer { lock.unlock() }
        for id in ids { run("INSERT OR IGNORE INTO group_judged (grp, message) VALUES (?, ?)", [group, id]) }
    }

    /// How many mails the model was asked about for a group.
    public func judgedCount(_ group: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT COUNT(*) FROM group_judged WHERE grp = ?", [group]).first.map { Int(int($0[0])) } ?? 0
    }

    /// The rule of a group changed: every mail is asked about again.
    public func clearJudged(_ group: String) {
        lock.lock(); defer { lock.unlock() }
        run("DELETE FROM group_judged WHERE grp = ?", [group])
    }

    /// Changes whenever inbox mail comes in or gets its text, so groups know there is something to look at.
    public func groupStamp() -> String {
        lock.lock(); defer { lock.unlock() }
        // Anything written since the last look changes it. Counting the inbox would mean reading all of it.
        return "\(sqlite3_total_changes(db))"
    }

    /// Every mail a list holds (not one row for each conversation).
    public func mails(_ query: MailListQuery, unreadOnly: Bool = false, now: Date = Date()) -> [MailRow] {
        lock.lock(); defer { lock.unlock() }
        let (where_, args) = scope(query, now: now.timeIntervalSince1970)
        let columns = Self.columns.split(separator: ",").map { "m." + $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: ", ")
        return queryRows("SELECT \(columns) FROM messages m WHERE \(where_)\(unreadOnly ? " AND m.seen = 0" : "") ORDER BY m.date DESC", args).map(row)
    }

    /// Groups whose mail does not show in the inbox lists: ids of your own groups, and "kind:receipt" for a sort of mail.
    public func setGroupsOut(_ groups: [String]) {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        exec("DELETE FROM group_out")
        for group in groups { run("INSERT OR IGNORE INTO group_out (grp) VALUES (?)", [group]) }
        exec("COMMIT")
    }

    /// The groups one mail is in.
    public func groups(of message: Int64) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT grp FROM group_mail WHERE message = ?", [message]).map { text($0[0]) }
    }

    /// Mail that is still there for a group to hold: gone mail leaves its groups.
    public func pruneGroupMail() {
        lock.lock(); defer { lock.unlock() }
        exec("DELETE FROM group_mail WHERE message NOT IN (SELECT id FROM messages)")
        exec("DELETE FROM group_judged WHERE message NOT IN (SELECT id FROM messages)")
    }

    /// Inbox mail for a rule to look at, newest first. `after` leaves out mail that was looked at before.
    public func inboxMail(after id: Int64 = 0, limit: Int = 100_000) -> [MailRow] {
        lock.lock(); defer { lock.unlock() }
        return rows("WHERE role = 'inbox' AND id > ? ORDER BY date DESC LIMIT ?", [id, limit])
    }

    /// The highest mail number there is, to notice mail that came in by any way.
    public func newestID() -> Int64 {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT COALESCE(MAX(id), 0) FROM messages", []).first.map { int($0[0]) } ?? 0
    }

    /// Every conversation a list holds, for doing one thing to all of them.
    public func allThreads(_ query: MailListQuery, now: Date = Date()) -> [MailThreadRow] {
        threads(query, limit: 100_000, now: now)
    }

    // MARK: Snooze

    /// Hides a conversation until a time. Nil brings it back now.
    public func snooze(thread: String, account: String, until: Date?) {
        lock.lock(); defer { lock.unlock() }
        if let until {
            run("INSERT OR REPLACE INTO snoozes (account, thread, until) VALUES (?, ?, ?)", [account, thread, until.timeIntervalSince1970])
        } else {
            run("DELETE FROM snoozes WHERE account = ? AND thread = ?", [account, thread])
        }
    }

    /// Snoozes whose time has come: they are removed, and handed back so a notice can be shown.
    public func wakeSnoozes(now: Date = Date()) -> [(account: String, thread: String)] {
        lock.lock(); defer { lock.unlock() }
        let due = queryRows("SELECT account, thread FROM snoozes WHERE until <= ?", [now.timeIntervalSince1970]).map { (account: text($0[0]), thread: text($0[1])) }
        if !due.isEmpty { run("DELETE FROM snoozes WHERE until <= ?", [now.timeIntervalSince1970]) }
        return due
    }

    /// When the next snooze ends, to set a timer for it.
    public func nextSnooze() -> Date? {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT MIN(until) FROM snoozes", []).first.flatMap { $0[0].map { Date(timeIntervalSince1970: real($0)) } }
    }

    // MARK: Invites

    /// Remembers what you answered to an invite, and which waiting mail carries the answer.
    public func setInviteAnswer(uid: String, answer: String, out: String) {
        lock.lock(); defer { lock.unlock() }
        guard !uid.isEmpty else { return }
        run("INSERT OR REPLACE INTO invite_answers (uid, answer, out, at) VALUES (?, ?, ?, ?)", [uid, answer, out, Date().timeIntervalSince1970])
        // Old answers are let go: nobody looks at last year's invites.
        run("DELETE FROM invite_answers WHERE uid NOT IN (SELECT uid FROM invite_answers ORDER BY at DESC LIMIT 500)", [])
    }

    /// "ACCEPTED", "TENTATIVE", "DECLINED", or "" when you did not answer.
    public func inviteAnswer(uid: String) -> String {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT answer FROM invite_answers WHERE uid = ?", [uid]).first.map { text($0[0]) } ?? ""
    }

    /// The answer was taken back before it left: it is as if you never answered.
    public func removeInviteAnswer(out: String) {
        lock.lock(); defer { lock.unlock() }
        run("DELETE FROM invite_answers WHERE out = ?", [out])
    }

    // MARK: Follow-up reminders

    /// Notes the wish to be reminded about a mail that waits to be sent. Nothing counts down before it has gone.
    public func planFollowUp(id: String, account: String, messageID: String, people: [String], subject: String, days: Int) {
        lock.lock(); defer { lock.unlock() }
        guard days > 0 else { run("DELETE FROM followups WHERE id = ? AND state = 'queued'", [id]); return }
        run("INSERT OR REPLACE INTO followups (id, account, message_id, people, subject, days, state) VALUES (?, ?, ?, ?, ?, ?, 'queued')",
            [id, account, Self.bareID(messageID), people.joined(separator: "\n"), subject, Int64(days)])
    }

    /// The days asked for on a mail that has not gone yet. 0 when no reminder was asked for.
    public func plannedFollowUp(id: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT days FROM followups WHERE id = ? AND state = 'queued'", [id]).first.map { Int(int($0[0])) } ?? 0
    }

    /// The mail has gone: the days start to count.
    public func startFollowUp(id: String, sent: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        run("UPDATE followups SET state = 'waiting', sent = ?, due = ? + days * 86400.0 WHERE id = ? AND state = 'queued'",
            [sent.timeIntervalSince1970, sent.timeIntervalSince1970, id])
    }

    public func removeFollowUp(id: String) {
        lock.lock(); defer { lock.unlock() }
        run("DELETE FROM followups WHERE id = ?", [id])
    }

    /// A new day for a reminder. One that was due waits again.
    public func setFollowUp(id: String, due: Date) {
        lock.lock(); defer { lock.unlock() }
        run("UPDATE followups SET due = ?, state = 'waiting' WHERE id = ? AND state != 'queued'", [due.timeIntervalSince1970, id])
    }

    /// Every reminder for a mail that has gone: the ones that are due first, then the next to come.
    public func followUps() -> [MailFollowUp] {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT id, account, message_id, people, subject, sent, due, state FROM followups WHERE state != 'queued' ORDER BY state = 'due' DESC, due", [])
            .map(followUp)
    }

    private func followUp(_ row: [Any?]) -> MailFollowUp {
        MailFollowUp(id: text(row[0]), account: text(row[1]), messageID: text(row[2]),
                     people: text(row[3]).split(separator: "\n").map(String.init), subject: text(row[4]),
                     sent: Date(timeIntervalSince1970: real(row[5])), due: Date(timeIntervalSince1970: real(row[6])), state: text(row[7]))
    }

    /// Takes away the reminders whose mail got an answer from someone else, and tells how many.
    @discardableResult
    public func dropAnsweredFollowUps() -> Int {
        lock.lock(); defer { lock.unlock() }
        let answered = queryRows("""
        SELECT f.id FROM followups f WHERE f.state != 'queued' AND f.message_id != '' AND EXISTS (
            SELECT 1 FROM messages m WHERE m.account = f.account AND m.mine = 0 AND m.date >= f.sent - 60
                AND (instr(m.in_reply_to, f.message_id) > 0 OR instr(m.refs, f.message_id) > 0))
        """, []).map { text($0[0]) }
        for id in answered { run("DELETE FROM followups WHERE id = ?", [id]) }
        return answered.count
    }

    /// Reminders whose day has come: they turn to "due" and are handed back once, so a notice can be shown.
    public func dueFollowUps(now: Date = Date()) -> [MailFollowUp] {
        lock.lock(); defer { lock.unlock() }
        let due = queryRows("SELECT id, account, message_id, people, subject, sent, due, state FROM followups WHERE state = 'waiting' AND due <= ?",
                            [now.timeIntervalSince1970]).map(followUp)
        for one in due { run("UPDATE followups SET state = 'due' WHERE id = ?", [one.id]) }
        return due.map { var d = $0; d.state = "due"; return d }
    }

    public func followUpsDue() -> Int {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT COUNT(*) FROM followups WHERE state = 'due'", []).first.map { Int(int($0[0])) } ?? 0
    }

    /// A Message-ID without its angle brackets, as it is looked for in other mails.
    static func bareID(_ id: String) -> String {
        id.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n"))
    }

    // MARK: Senders and people

    /// "yes", "no" or "" (not asked yet).
    public func verdict(for address: String) -> String {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT verdict FROM senders WHERE address = ?", [address.lowercased()]).first.map { text($0[0]) } ?? ""
    }

    public func setVerdict(_ verdict: String, for address: String) {
        lock.lock(); defer { lock.unlock() }
        run("INSERT INTO senders (address, verdict) VALUES (?, ?) ON CONFLICT (address) DO UPDATE SET verdict = excluded.verdict", [address.lowercased(), verdict])
    }

    /// Remote pictures from this sender load without asking.
    public func picturesAllowed(for address: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT pictures FROM senders WHERE address = ?", [address.lowercased()]).first.map { int($0[0]) != 0 } ?? false
    }

    public func setPicturesAllowed(_ allowed: Bool, for address: String) {
        lock.lock(); defer { lock.unlock() }
        run("INSERT INTO senders (address, pictures) VALUES (?, ?) ON CONFLICT (address) DO UPDATE SET pictures = excluded.pictures", [address.lowercased(), allowed ? 1 : 0])
    }

    /// You have written to this address before.
    public func haveWritten(to address: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT written FROM people WHERE address = ?", [address.lowercased()]).first.map { int($0[0]) > 0 } ?? false
    }

    /// Domains you write to, to spot a lookalike of one of them.
    public func knownDomains(limit: Int = 300) -> [String] {
        lock.lock(); defer { lock.unlock() }
        let rows = queryRows("SELECT address FROM people WHERE written > 0 ORDER BY written DESC LIMIT ?", [limit])
        return Array(Set(rows.compactMap { text($0[0]).split(separator: "@").last.map(String.init) })).sorted()
    }

    /// People to offer while an address is typed: those you write to most come first.
    public func people(matching typed: String, limit: Int = 8) -> [MailPerson] {
        lock.lock(); defer { lock.unlock() }
        let like = "%" + typed.lowercased().replacingOccurrences(of: "%", with: "") + "%"
        return queryRows("""
        SELECT name, address FROM people WHERE (address LIKE ? OR LOWER(name) LIKE ?) AND address NOT LIKE '%noreply%' AND address NOT LIKE '%no-reply%'
        ORDER BY written DESC, received DESC, last DESC LIMIT ?
        """, [like, like, limit]).map { MailPerson(name: text($0[0]), address: text($0[1])) }
    }

    // MARK: Going out

    public func queue(_ mail: MailOutgoing) {
        lock.lock(); defer { lock.unlock() }
        guard let statement = prepare("""
        INSERT OR REPLACE INTO outbox (id, account, sender, recipients, subject, raw, send_at, state, error, answering, created, origin)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, [mail.id, mail.account, mail.sender, json(mail.recipients), mail.subject, mail.raw, mail.sendAt.timeIntervalSince1970, mail.state,
              mail.error, mail.answering, mail.created.timeIntervalSince1970, mail.origin]) else { return }
        sqlite3_step(statement)
        sqlite3_finalize(statement)
    }

    public func outbox(account: String? = nil) -> [MailOutgoing] {
        lock.lock(); defer { lock.unlock() }
        guard let statement = prepare("SELECT id, account, sender, recipients, subject, raw, send_at, state, error, answering, created, origin FROM outbox"
                                      + (account == nil ? "" : " WHERE account = ?") + " ORDER BY send_at", account.map { [$0] } ?? []) else { return [] }
        defer { sqlite3_finalize(statement) }
        var out: [MailOutgoing] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            func string(_ column: Int32) -> String { sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "" }
            let size = Int(sqlite3_column_bytes(statement, 5))
            let raw = sqlite3_column_blob(statement, 5).map { Data(bytes: $0, count: size) } ?? Data()
            out.append(MailOutgoing(id: string(0), account: string(1), sender: string(2),
                                    recipients: (try? JSONDecoder().decode([String].self, from: Data(string(3).utf8))) ?? [],
                                    subject: string(4), raw: raw, sendAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 6)),
                                    state: string(7), error: string(8), answering: sqlite3_column_int64(statement, 9),
                                    created: Date(timeIntervalSince1970: sqlite3_column_double(statement, 10)), origin: string(11)))
        }
        return out
    }

    public func setOutgoing(id: String, state: String, error: String = "") {
        lock.lock(); defer { lock.unlock() }
        run("UPDATE outbox SET state = ?, error = ? WHERE id = ?", [state, error, id])
    }

    public func removeOutgoing(id: String) {
        lock.lock(); defer { lock.unlock() }
        run("DELETE FROM outbox WHERE id = ?", [id])
    }

    // MARK: Mail that lives on this Mac only (POP)

    /// The folders of an account whose server has nothing but an inbox. They exist on this Mac alone.
    public static let localBoxes: [(path: String, name: String, role: String)] = [
        ("INBOX", "Inbox", "inbox"), ("Sent", "Sent", "sent"), ("Drafts", "Drafts", "drafts"),
        ("Archive", "Archive", "archive"), ("Junk", "Junk", "junk"), ("Trash", "Trash", "trash"),
    ]

    /// Makes the folders of a POP account when they are not there yet.
    public func makeLocalBoxes(account: String) {
        lock.lock(); defer { lock.unlock() }
        guard !forgotten.contains(account) else { return }
        for box in Self.localBoxes {
            run("INSERT OR IGNORE INTO mailboxes (account, path, name, role, uidvalidity, uidnext) VALUES (?, ?, ?, ?, 1, 1)",
                [account, box.path, box.name, box.role])
        }
    }

    /// The next free number in a folder that lives on this Mac, and the one after it is taken.
    private func takeLocalUID(account: String, path: String) -> Int64 {
        let noted = queryRows("SELECT uidnext FROM mailboxes WHERE account = ? AND path = ?", [account, path]).first.map { int($0[0]) } ?? 1
        let used = queryRows("SELECT MAX(uid) FROM messages WHERE account = ? AND mailbox = ?", [account, path]).first.map { int($0[0]) } ?? 0
        let next = max(noted, used + 1, 1)
        run("UPDATE mailboxes SET uidnext = ? WHERE account = ? AND path = ?", [next + 1, account, path])
        return next
    }

    /// Puts a whole mail into a folder that lives on this Mac: its row, its source and its words.
    /// - Returns: the new row, or nil when the mail could not be kept (then nothing of it stays).
    @discardableResult
    public func addLocal(_ mail: MailIncoming, raw: Data, account: String, mailbox: String, own: [String], trusted: [String] = []) -> Int64? {
        lock.lock(); defer { lock.unlock() }
        guard seal != nil, mailboxes(account: account).contains(where: { $0.path == mailbox }) else { return nil }
        var mail = mail
        mail.uid = UInt32(clamping: takeLocalUID(account: account, path: mailbox))
        guard let id = upsert([mail], account: account, mailbox: mailbox, own: own).first, let row = message(id: id) else { return nil }
        saveBody(id: id, raw: raw, facts: MailDigest.facts(raw, row: row, own: own, trusted: trusted))
        guard message(id: id)?.hasBody == true else {
            dropMessage(id: id, account: account)
            return nil
        }
        return id
    }

    /// A row for a mail whose source is not on this Mac yet: only its headers were read.
    public func upsertLocalHeader(_ mail: MailIncoming, account: String, mailbox: String, own: [String]) -> Int64? {
        lock.lock(); defer { lock.unlock() }
        guard mailboxes(account: account).contains(where: { $0.path == mailbox }) else { return nil }
        var mail = mail
        mail.uid = UInt32(clamping: takeLocalUID(account: account, path: mailbox))
        return upsert([mail], account: account, mailbox: mailbox, own: own).first
    }

    /// Moves mail between folders that live on this Mac. The rows stay, and with them their sources and
    /// their place in the search.
    public func moveLocal(ids: [Int64], to path: String) {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        for id in ids {
            guard let row = queryRows("SELECT account, mailbox FROM messages WHERE id = ?", [id]).first, text(row[1]) != path else { continue }
            let account = text(row[0])
            guard let role = queryRows("SELECT role FROM mailboxes WHERE account = ? AND path = ?", [account, path]).first.map({ text($0[0]) }) else { continue }
            // Moving a mail never makes it yours, and out of Sent and Drafts it stops being yours.
            let keepsMine = Self.ownFolders.contains(role) ? 1 : 0
            run("UPDATE messages SET mailbox = ?, role = ?, uid = ?, mine = mine * ? WHERE id = ?",
                [path, role, takeLocalUID(account: account, path: path), keepsMine, id])
        }
        exec("COMMIT")
    }

    /// What is known of one mail in a POP inbox.
    public struct POPKnown: Equatable, Sendable {
        public var uidl: String
        /// Its row here, or 0 when it has none (not copied yet, or deleted here since).
        public var message: Int64
        /// When its source was copied to this Mac (seconds since 1970). 0 when it was not.
        public var got: Double
        /// It is to be removed from the server on the next visit.
        public var doomed: Bool
        public var size: Int
        /// Its number in the inbox the last time the server listed it: a higher number came later.
        public var place: Int
    }

    public func popKnown(account: String) -> [String: POPKnown] {
        lock.lock(); defer { lock.unlock() }
        var out: [String: POPKnown] = [:]
        for row in queryRows("SELECT uidl, message, got, doomed, size, place FROM pop_mail WHERE account = ?", [account]) {
            let uidl = text(row[0])
            out[uidl] = POPKnown(uidl: uidl, message: int(row[1]), got: row[2] as? Double ?? Double(int(row[2])), doomed: int(row[3]) != 0,
                                 size: Int(int(row[4])), place: Int(int(row[5])))
        }
        return out
    }

    /// Notes what the server lists now: new names are added, known ones get their new place.
    public func popList(account: String, _ items: [POPItem], now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        guard !forgotten.contains(account) else { return }
        exec("BEGIN")
        let when = now.timeIntervalSince1970
        for item in items {
            run("""
            INSERT INTO pop_mail (account, uidl, listed, place, size) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT (account, uidl) DO UPDATE SET listed = excluded.listed, place = excluded.place, size = excluded.size
            """, [account, item.uidl, when, item.number, item.size])
        }
        // A name the server has not listed for a month will not come back: it need not be remembered.
        run("DELETE FROM pop_mail WHERE account = ? AND listed < ?", [account, when - 30 * 86400])
        exec("COMMIT")
    }

    /// A mail's source is on this Mac now.
    public func popGot(account: String, uidl: String, message: Int64, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        run("UPDATE pop_mail SET message = ?, got = ? WHERE account = ? AND uidl = ?", [message, now.timeIntervalSince1970, account, uidl])
    }

    /// A mail that is listed but only its headers are here (it is too big to take unasked).
    public func popHeadersOnly(account: String, uidl: String, message: Int64) {
        lock.lock(); defer { lock.unlock() }
        run("UPDATE pop_mail SET message = ? WHERE account = ? AND uidl = ?", [message, account, uidl])
    }

    /// Mail the server lists that is not on this Mac yet, the newest first.
    public func popWaiting(account: String, limit: Int) -> [POPKnown] {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT uidl, message, got, doomed, size, place FROM pop_mail WHERE account = ? AND got = 0 AND message = 0 ORDER BY place DESC LIMIT ?",
                         [account, limit]).map {
            POPKnown(uidl: text($0[0]), message: int($0[1]), got: 0, doomed: int($0[3]) != 0, size: Int(int($0[4])), place: Int(int($0[5])))
        }
    }

    /// How many mails the server lists that are not on this Mac yet.
    public func popWaitingCount(account: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return Int(queryRows("SELECT COUNT(*) FROM pop_mail WHERE account = ? AND got = 0 AND message = 0", [account]).first.map { int($0[0]) } ?? 0)
    }

    /// The server's name for a mail that is here, or nil.
    public func popName(of message: Int64) -> String? {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT uidl FROM pop_mail WHERE message = ?", [message]).first.map { text($0[0]) }
    }

    /// Marks mail to be removed from the server on the next visit.
    public func popDoom(messages ids: [Int64]) {
        lock.lock(); defer { lock.unlock() }
        for id in ids { run("UPDATE pop_mail SET doomed = 1 WHERE message = ?", [id]) }
    }

    /// The server has removed these: nothing is left to remember of them.
    public func popRemoved(account: String, uidls: [String]) {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        for uidl in uidls { run("DELETE FROM pop_mail WHERE account = ? AND uidl = ?", [account, uidl]) }
        exec("COMMIT")
    }

    // MARK: Mail from a JMAP server

    /// Where the next free mail number of a JMAP account is kept, beside the server's own states.
    static let jmapNumberKind = "kea-next-number"

    /// The numbers of these mails, by the server's name for them. A mail seen for the first time gets the next free number.
    /// - Parameter mails: the server's name for each mail, and for its source (the blob). In the order the numbers should rise.
    public func jmapNumbers(account: String, _ mails: [(email: String, blob: String)]) -> [String: UInt32] {
        lock.lock(); defer { lock.unlock() }
        guard !forgotten.contains(account) else { return [:] }
        var out: [String: UInt32] = [:]
        exec("BEGIN")
        // The highest number ever given is kept apart from the mails: when the newest mail is forgotten, its number
        // is not given to the next one, so nothing that was meant for the old mail can reach the new one.
        let noted = queryRows("SELECT state FROM jmap_state WHERE account = ? AND kind = ?", [account, Self.jmapNumberKind]).first.flatMap { Int64(text($0[0])) } ?? 1
        var next = max(noted, (queryRows("SELECT MAX(uid) FROM jmap_mail WHERE account = ?", [account]).first.map { int($0[0]) } ?? 0) + 1)
        let began = next
        for mail in mails where out[mail.email] == nil {
            if let row = queryRows("SELECT uid, blob FROM jmap_mail WHERE account = ? AND email = ?", [account, mail.email]).first {
                out[mail.email] = UInt32(clamping: int(row[0]))
                if !mail.blob.isEmpty, text(row[1]) != mail.blob { run("UPDATE jmap_mail SET blob = ? WHERE account = ? AND email = ?", [mail.blob, account, mail.email]) }
                continue
            }
            guard next < Int64(UInt32.max) else { break }
            run("INSERT INTO jmap_mail (account, email, uid, blob) VALUES (?, ?, ?, ?)", [account, mail.email, next, mail.blob])
            out[mail.email] = UInt32(next)
            next += 1
        }
        if next != began || noted != next {
            run("INSERT OR REPLACE INTO jmap_state (account, kind, state) VALUES (?, ?, ?)", [account, Self.jmapNumberKind, String(next)])
        }
        exec("COMMIT")
        return out
    }

    /// The server's name for the mail with this number, and for its source.
    public func jmapMail(account: String, uid: UInt32) -> (email: String, blob: String)? {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT email, blob FROM jmap_mail WHERE account = ? AND uid = ?", [account, Int64(uid)]).first.map { (text($0[0]), text($0[1])) }
    }

    /// The folders a mail sits in here.
    public func jmapPlaces(account: String, uid: UInt32) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT mailbox FROM messages WHERE account = ? AND uid = ?", [account, Int64(uid)]).map { text($0[0]) }
    }

    /// Which of these mails (by the server's names for them) are here, in one folder.
    public func jmapKnown(account: String, mailbox: String, among emails: [String]) -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        var out = Set<String>()
        for email in emails where !queryRows("""
            SELECT 1 FROM jmap_mail j JOIN messages m ON m.account = j.account AND m.uid = j.uid AND m.mailbox = ?
            WHERE j.account = ? AND j.email = ? LIMIT 1
            """, [mailbox, account, email]).isEmpty {
            out.insert(email)
        }
        return out
    }

    /// The mail of one folder that is here: the server's name for each, to its number.
    public func jmapKnown(account: String, mailbox: String) -> [String: UInt32] {
        lock.lock(); defer { lock.unlock() }
        var out: [String: UInt32] = [:]
        for row in queryRows("""
            SELECT j.email, j.uid FROM messages m JOIN jmap_mail j ON j.account = m.account AND j.uid = m.uid
            WHERE m.account = ? AND m.mailbox = ?
            """, [account, mailbox]) {
            out[text(row[0])] = UInt32(clamping: int(row[1]))
        }
        return out
    }

    /// Mail the server no longer has at all: gone from every folder here, and its number with it.
    public func jmapForget(account: String, emails: [String]) {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        for email in emails {
            guard let uid = queryRows("SELECT uid FROM jmap_mail WHERE account = ? AND email = ?", [account, email]).first.map({ int($0[0]) }) else { continue }
            for row in queryRows("SELECT id FROM messages WHERE account = ? AND uid = ?", [account, uid]) { dropMessage(id: int(row[0]), account: account) }
            // What still waited to be told to the server about this mail has nobody to be told about.
            run("DELETE FROM pending WHERE account = ? AND uid = ?", [account, uid])
            run("DELETE FROM jmap_mail WHERE account = ? AND email = ?", [account, email])
        }
        exec("COMMIT")
    }

    /// Where the server's list of changes was read up to, or nil when it was never read.
    public func jmapState(account: String, kind: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT state FROM jmap_state WHERE account = ? AND kind = ?", [account, kind]).first.map { text($0[0]) }
    }

    public func setJMAPState(account: String, kind: String, _ state: String?) {
        lock.lock(); defer { lock.unlock() }
        guard !forgotten.contains(account) else { return }
        guard let state else {
            run("DELETE FROM jmap_state WHERE account = ? AND kind = ?", [account, kind])
            return
        }
        run("INSERT OR REPLACE INTO jmap_state (account, kind, state) VALUES (?, ?, ?)", [account, kind, state])
    }

    /// When the oldest mail of a folder that is here came.
    public func oldestDate(account: String, mailbox: String) -> Date? {
        lock.lock(); defer { lock.unlock() }
        guard let row = queryRows("SELECT MIN(date), COUNT(*) FROM messages WHERE account = ? AND mailbox = ?", [account, mailbox]).first, int(row[1]) > 0 else { return nil }
        return Date(timeIntervalSince1970: real(row[0]))
    }

    /// Flags or folders are never told to a POP server: whatever waited to be told is dropped.
    public func dropPending(account: String) {
        lock.lock(); defer { lock.unlock() }
        run("DELETE FROM pending WHERE account = ?", [account])
    }

    // MARK: What the server still has to hear

    public func addPending(account: String, mailbox: String, uid: UInt32, kind: String, argument: String = "") {
        lock.lock(); defer { lock.unlock() }
        guard !forgotten.contains(account) else { return }
        run("INSERT INTO pending (account, mailbox, uid, kind, argument) VALUES (?, ?, ?, ?, ?)", [account, mailbox, Int64(uid), kind, argument])
    }

    public func pending(account: String) -> [MailPending] {
        lock.lock(); defer { lock.unlock() }
        return queryRows("SELECT id, account, mailbox, uid, kind, argument, tries FROM pending WHERE account = ? ORDER BY id", [account]).map {
            MailPending(id: int($0[0]), account: text($0[1]), mailbox: text($0[2]), uid: UInt32(int($0[3])), kind: text($0[4]), argument: text($0[5]), tries: Int(int($0[6])))
        }
    }

    public func removePending(ids: [Int64]) {
        lock.lock(); defer { lock.unlock() }
        for id in ids { run("DELETE FROM pending WHERE id = ?", [id]) }
    }

    public func triedPending(ids: [Int64]) {
        lock.lock(); defer { lock.unlock() }
        for id in ids { run("UPDATE pending SET tries = tries + 1 WHERE id = ?", [id]) }
    }

    // MARK: SQLite

    private func text(_ value: Any?) -> String { value as? String ?? "" }
    private func int(_ value: Any?) -> Int64 { value as? Int64 ?? Int64(value as? Double ?? 0) }
    private func real(_ value: Any?) -> Double { value as? Double ?? Double(value as? Int64 ?? 0) }

    private func json<T: Encodable>(_ value: T) -> String {
        (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    private func people(_ json: String) -> [MailPerson] {
        (try? JSONDecoder().decode([MailPerson].self, from: Data(json.utf8))) ?? []
    }

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func prepare(_ sql: String, _ args: [Any]) -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        for (i, arg) in args.enumerated() {
            let index = Int32(i + 1)
            switch arg {
            case let v as String: sqlite3_bind_text(statement, index, v, -1, Self.transient)
            case let v as Substring: sqlite3_bind_text(statement, index, String(v), -1, Self.transient)
            case let v as Double: sqlite3_bind_double(statement, index, v)
            case let v as Int64: sqlite3_bind_int64(statement, index, v)
            case let v as Int: sqlite3_bind_int64(statement, index, Int64(v))
            case let v as Data: _ = v.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(v.count), Self.transient) }
            default: sqlite3_bind_null(statement, index)
            }
        }
        return statement
    }

    private func run(_ sql: String, _ args: [Any]) {
        guard let statement = prepare(sql, args) else { return }
        sqlite3_step(statement)
        sqlite3_finalize(statement)
    }

    private func queryRows(_ sql: String, _ args: [Any]) -> [[Any?]] {
        guard let statement = prepare(sql, args) else { return [] }
        defer { sqlite3_finalize(statement) }
        var rows: [[Any?]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [Any?] = []
            for column in 0..<sqlite3_column_count(statement) {
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: row.append(sqlite3_column_int64(statement, column))
                case SQLITE_FLOAT: row.append(sqlite3_column_double(statement, column))
                case SQLITE_TEXT: row.append(String(cString: sqlite3_column_text(statement, column)))
                case SQLITE_BLOB:
                    let size = Int(sqlite3_column_bytes(statement, column))
                    row.append(sqlite3_column_blob(statement, column).map { Data(bytes: $0, count: size) } ?? Data())
                default: row.append(nil)
                }
            }
            rows.append(row)
        }
        return rows
    }
}
