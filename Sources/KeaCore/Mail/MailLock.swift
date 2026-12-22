import CryptoKit
import Foundation
import SQLite3

/// Locks what Mail keeps on this Mac. One secret key (the app keeps it in the Mac's Keychain) makes two working
/// keys: one for the database's pages, one for whole files such as a mail's source.
/// Everything is sealed with AES-GCM: without the key the bytes say nothing, and a changed byte is noticed.
public struct MailSeal: Sendable {
    let pages: SymmetricKey
    let files: SymmetricKey
    private static let mark = Data("KML1".utf8)

    /// - Parameter key: 32 secret bytes.
    public init?(key: Data) {
        guard key.count == 32 else { return nil }
        let secret = SymmetricKey(data: key)
        pages = HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, info: Data("kea.mail.pages.1".utf8), outputByteCount: 32)
        files = HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, info: Data("kea.mail.files.1".utf8), outputByteCount: 32)
    }

    /// A new secret key.
    public static func newKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    /// Seals a whole file. `name` says which file it is: a sealed file put under another name will not open.
    public func seal(_ data: Data, name: String) -> Data? {
        guard let sealed = try? AES.GCM.seal(data, using: files, authenticating: Data(name.utf8)).combined else { return nil }
        return Self.mark + sealed
    }

    /// The file's own bytes, or nil when the key does not fit, the name is another one, or a byte was changed.
    public func open(_ sealed: Data, name: String) -> Data? {
        guard sealed.count >= Self.mark.count + LockedFiles.extra, Self.isSealed(sealed),
              let box = try? AES.GCM.SealedBox(combined: Data(sealed.dropFirst(Self.mark.count))) else { return nil }
        return try? AES.GCM.open(box, using: files, authenticating: Data(name.utf8))
    }

    public static func isSealed(_ data: Data) -> Bool { data.prefix(mark.count) == mark }
}

/// What the layer below remembers about one open file.
final class LockedFile {
    let key: SymmetricKey
    /// Which of the database's files this is. It is part of every slot's check, so a slot of one file cannot pass for another's.
    let role: UInt8
    /// A journal or a write-ahead log. See `LockedFiles.readSlot`.
    let forgiving: Bool

    init(key: SymmetricKey, role: UInt8, forgiving: Bool) {
        self.key = key
        self.role = role
        self.forgiving = forgiving
    }

    /// What a slot is checked against besides its bytes: where it sits, and in which file.
    func label(_ index: Int64) -> Data {
        var out = withUnsafeBytes(of: UInt64(index).littleEndian) { Data($0) }
        out.append(role)
        return out
    }
}

/// The start of the memory SQLite gives for one open file: what SQLite itself looks at, then ours.
/// The real file's own memory follows right after.
struct LockedHead {
    var base: sqlite3_file
    var state: UnsafeMutableRawPointer?
}

/// SQLite's files, kept sealed.
///
/// This sits between SQLite and the disk (a "VFS"). SQLite reads and writes its database, its journal and its
/// write-ahead log as it always does; here every 4096 bytes of them become one sealed slot on disk:
/// 12 bytes of nonce, the bytes themselves, 16 bytes of check. A slot is sealed anew, with a new nonce, each time
/// any of it changes. Only the last slot of a file may be short, so the file's own size follows from its size on disk.
///
/// SQLite is told two things about this "disk": a sector is 4096 bytes, and a write may spoil the whole sector it
/// touches (no "powersafe overwrite"). Both are true here: a slot torn by a power cut fails its check as a whole.
/// SQLite already guards against exactly that, as long as the database syncs on every commit (`synchronous=FULL`).
enum LockedFiles {
    /// Open a database with this: `sqlite3_open_v2(path, &db, flags, LockedFiles.name)`.
    static let name = "kea-locked"
    /// A file's own bytes in one slot.
    static let plain = 4096
    /// What sealing adds to a slot: nonce and check.
    static let extra = 28
    static let slot = plain + extra

    private static let readFailed = SQLITE_IOERR | (1 << 8)
    private static let shortRead = SQLITE_IOERR | (2 << 8)
    private static let writeFailed = SQLITE_IOERR | (3 << 8)

    private static let guardLock = NSLock()
    nonisolated(unsafe) private static var keys: [String: SymmetricKey] = [:]
    nonisolated(unsafe) private static var real: UnsafeMutablePointer<sqlite3_vfs>!
    nonisolated(unsafe) private static var methods: UnsafeMutablePointer<sqlite3_io_methods>!
    private static let ready: Bool = setUp()

    // MARK: Keys

    /// Says which key seals the database at `path`, with its journal and its log. Call it before opening.
    @discardableResult
    static func use(_ key: SymmetricKey, for path: String) -> Bool {
        guard ready else { return false }
        let full = fullPath(path)
        guardLock.lock()
        keys[full] = key
        guardLock.unlock()
        return true
    }

    static func forget(_ path: String) {
        guard ready else { return }
        let full = fullPath(path)
        guardLock.lock()
        keys[full] = nil
        guardLock.unlock()
    }

    /// The path as SQLite will hand it to this layer.
    private static func fullPath(_ path: String) -> String {
        var out = [CChar](repeating: 0, count: Int(real.pointee.mxPathname) + 1)
        let rc = path.withCString { real.pointee.xFullPathname(real, $0, Int32(out.count), &out) }
        // 512 is "fine, and there was a link on the way".
        return rc == SQLITE_OK || rc == 512 ? String(cString: out) : path
    }

    /// Whether `key` is the one the database at `path` was sealed with. True too when there is no database yet.
    /// Asked before SQLite gets near the files: with a wrong key SQLite would take a good log for an empty one
    /// and throw it away.
    static func fits(_ key: SymmetricKey, path: String) -> Bool {
        func first(_ file: String, role: UInt8) -> Bool? {
            guard let handle = FileHandle(forReadingAtPath: file) else { return nil }
            defer { try? handle.close() }
            guard let sealed = try? handle.read(upToCount: slot), sealed.count > extra else { return nil }
            guard let box = try? AES.GCM.SealedBox(combined: sealed) else { return false }
            return (try? AES.GCM.open(box, using: key, authenticating: LockedFile(key: key, role: role, forgiving: false).label(0))) != nil
        }
        switch first(path, role: 1) {
        case true?: return true
        // No database, or an empty one: a log beside it, if there is one, has to fit.
        case nil: return first(path + "-wal", role: 3) != false
        // The first page can be torn by a power cut while it was being copied out of the log; then the log still has it.
        case false?: return first(path + "-wal", role: 3) == true
        }
    }

    // MARK: Setting up

    private static func setUp() -> Bool {
        guard let found = sqlite3_vfs_find(nil) else { return false }
        real = found

        let io = UnsafeMutablePointer<sqlite3_io_methods>.allocate(capacity: 1)
        io.initialize(to: sqlite3_io_methods())
        // 2: with the shared memory a write-ahead log needs, without memory mapping (which would go around this layer).
        io.pointee.iVersion = 2
        io.pointee.xClose = { file in LockedFiles.close(file) }
        io.pointee.xRead = { file, buffer, amount, offset in LockedFiles.read(file, buffer, amount, offset) }
        io.pointee.xWrite = { file, buffer, amount, offset in LockedFiles.write(file, buffer, Int(amount), offset) }
        io.pointee.xTruncate = { file, size in LockedFiles.truncate(file, size) }
        io.pointee.xSync = { file, flags in
            let below = LockedFiles.inner(file)
            return below.pointee.pMethods.pointee.xSync(below, flags)
        }
        io.pointee.xFileSize = { file, size in
            let (rc, sealed) = LockedFiles.sealedSize(file)
            size?.pointee = LockedFiles.plainSize(sealed)
            return rc
        }
        io.pointee.xLock = { file, level in
            let below = LockedFiles.inner(file)
            return below.pointee.pMethods.pointee.xLock(below, level)
        }
        io.pointee.xUnlock = { file, level in
            let below = LockedFiles.inner(file)
            return below.pointee.pMethods.pointee.xUnlock(below, level)
        }
        io.pointee.xCheckReservedLock = { file, out in
            let below = LockedFiles.inner(file)
            return below.pointee.pMethods.pointee.xCheckReservedLock(below, out)
        }
        io.pointee.xFileControl = { file, op, arg in
            switch op {
            // Hints about sizes on disk: ours differ from SQLite's, so they are not passed on.
            case SQLITE_FCNTL_SIZE_HINT, SQLITE_FCNTL_CHUNK_SIZE, SQLITE_FCNTL_MMAP_SIZE: return SQLITE_NOTFOUND
            default:
                let below = LockedFiles.inner(file)
                return below.pointee.pMethods.pointee.xFileControl(below, op, arg)
            }
        }
        io.pointee.xSectorSize = { _ in Int32(LockedFiles.plain) }
        io.pointee.xDeviceCharacteristics = { _ in 0 }
        // The log's shared memory holds page numbers, no page content: the real file keeps it.
        io.pointee.xShmMap = { file, page, size, extend, out in
            let below = LockedFiles.inner(file)
            guard let methods = below.pointee.pMethods, methods.pointee.iVersion >= 2, let map = methods.pointee.xShmMap else { return SQLITE_IOERR }
            return map(below, page, size, extend, out)
        }
        io.pointee.xShmLock = { file, offset, count, flags in
            let below = LockedFiles.inner(file)
            guard let methods = below.pointee.pMethods, methods.pointee.iVersion >= 2, let lock = methods.pointee.xShmLock else { return SQLITE_IOERR }
            return lock(below, offset, count, flags)
        }
        io.pointee.xShmBarrier = { file in
            let below = LockedFiles.inner(file)
            if let methods = below.pointee.pMethods, methods.pointee.iVersion >= 2 { methods.pointee.xShmBarrier?(below) }
        }
        io.pointee.xShmUnmap = { file, delete in
            let below = LockedFiles.inner(file)
            guard let methods = below.pointee.pMethods, methods.pointee.iVersion >= 2, let unmap = methods.pointee.xShmUnmap else { return SQLITE_OK }
            return unmap(below, delete)
        }
        methods = io

        // Everything that is not about a file's bytes is the real layer's: its copy is taken whole.
        let vfs = UnsafeMutablePointer<sqlite3_vfs>.allocate(capacity: 1)
        vfs.initialize(to: found.pointee)
        vfs.pointee.szOsFile = found.pointee.szOsFile + Int32(MemoryLayout<LockedHead>.stride)
        vfs.pointee.pNext = nil
        vfs.pointee.zName = UnsafePointer(strdup(name))
        vfs.pointee.pAppData = nil
        vfs.pointee.xOpen = { _, name, file, flags, outFlags in LockedFiles.open(name, file, flags, outFlags) }
        vfs.pointee.xDelete = { _, name, sync in LockedFiles.real.pointee.xDelete(LockedFiles.real, name, sync) }
        vfs.pointee.xAccess = { _, name, flags, out in LockedFiles.real.pointee.xAccess(LockedFiles.real, name, flags, out) }
        vfs.pointee.xFullPathname = { _, name, size, out in LockedFiles.real.pointee.xFullPathname(LockedFiles.real, name, size, out) }
        return sqlite3_vfs_register(vfs, 0) == SQLITE_OK
    }

    // MARK: One file

    /// The real file's memory, right after ours.
    private static func inner(_ file: UnsafeMutablePointer<sqlite3_file>?) -> UnsafeMutablePointer<sqlite3_file> {
        UnsafeMutableRawPointer(file!).advanced(by: MemoryLayout<LockedHead>.stride).assumingMemoryBound(to: sqlite3_file.self)
    }

    private static func state(_ file: UnsafeMutablePointer<sqlite3_file>?) -> LockedFile? {
        guard let file else { return nil }
        let head = UnsafeMutableRawPointer(file).assumingMemoryBound(to: LockedHead.self)
        return head.pointee.state.map { Unmanaged<LockedFile>.fromOpaque($0).takeUnretainedValue() }
    }

    /// The key and the part a file plays, from its name. Nil for a file this layer has no key for: it is not opened.
    private static func made(_ name: UnsafePointer<CChar>?, _ flags: Int32) -> LockedFile? {
        guard let name else {
            // A file SQLite makes for itself and deletes when it is done: sealed with a key nobody keeps.
            return LockedFile(key: SymmetricKey(size: .bits256), role: 9, forgiving: false)
        }
        var path = String(cString: name)
        var role: UInt8 = 1
        var forgiving = false
        if flags & SQLITE_OPEN_MAIN_JOURNAL != 0, path.hasSuffix("-journal") {
            path.removeLast(8); role = 2; forgiving = true
        } else if flags & SQLITE_OPEN_WAL != 0, path.hasSuffix("-wal") {
            path.removeLast(4); role = 3; forgiving = true
        } else if flags & SQLITE_OPEN_MAIN_DB == 0 {
            return nil
        }
        guardLock.lock()
        defer { guardLock.unlock() }
        return keys[path].map { LockedFile(key: $0, role: role, forgiving: forgiving) }
    }

    private static func open(_ name: UnsafePointer<CChar>?, _ file: UnsafeMutablePointer<sqlite3_file>?, _ flags: Int32,
                             _ outFlags: UnsafeMutablePointer<Int32>?) -> Int32 {
        guard let file else { return SQLITE_CANTOPEN }
        let head = UnsafeMutableRawPointer(file).bindMemory(to: LockedHead.self, capacity: 1)
        // With no methods set, SQLite will not call close on a file that never opened.
        head.pointee.base.pMethods = nil
        head.pointee.state = nil
        guard let made = made(name, flags) else { return SQLITE_CANTOPEN }
        let below = inner(file)
        below.pointee.pMethods = nil
        let rc = real.pointee.xOpen(real, name, below, flags, outFlags)
        guard rc == SQLITE_OK else {
            if let methods = below.pointee.pMethods { _ = methods.pointee.xClose(below) }
            return rc
        }
        head.pointee.state = Unmanaged.passRetained(made).toOpaque()
        head.pointee.base.pMethods = UnsafePointer(methods)
        return SQLITE_OK
    }

    private static func close(_ file: UnsafeMutablePointer<sqlite3_file>?) -> Int32 {
        guard let file else { return SQLITE_OK }
        let head = UnsafeMutableRawPointer(file).assumingMemoryBound(to: LockedHead.self)
        let below = inner(file)
        var rc = SQLITE_OK
        if let methods = below.pointee.pMethods { rc = methods.pointee.xClose(below) }
        if let state = head.pointee.state { Unmanaged<LockedFile>.fromOpaque(state).release() }
        head.pointee.state = nil
        head.pointee.base.pMethods = nil
        return rc
    }

    // MARK: Sizes

    private static func sealedSize(_ file: UnsafeMutablePointer<sqlite3_file>?) -> (Int32, Int64) {
        let below = inner(file)
        var size: Int64 = 0
        let rc = below.pointee.pMethods.pointee.xFileSize(below, &size)
        return (rc, rc == SQLITE_OK ? size : 0)
    }

    /// The file's own size, from its size on disk: whole slots, and maybe one short slot at the end.
    /// An end too short to be a slot (a write cut off by a power cut) counts for nothing.
    static func plainSize(_ sealed: Int64) -> Int64 {
        let whole = sealed / Int64(slot), rest = sealed % Int64(slot)
        return whole * Int64(plain) + (rest > Int64(extra) ? rest - Int64(extra) : 0)
    }

    // MARK: Slots

    /// One slot's own bytes: up to 4096 of them, none when the file ends before the slot.
    ///
    /// A slot that fails its check was torn by a power cut in the middle of a write, or changed by someone else.
    /// In the database itself that is an error. In a journal or a log it reads as zeros: SQLite expects a torn end
    /// there, has its own checks for it, and stops at the last good entry. An error would stop it from recovering at all.
    private static func readSlot(_ file: UnsafeMutablePointer<sqlite3_file>?, _ state: LockedFile, _ index: Int64, _ sealedSize: Int64) -> (Int32, Data) {
        let at = index * Int64(slot)
        let have = min(Int64(slot), sealedSize - at)
        guard have > Int64(extra) else { return (SQLITE_OK, Data()) }
        let below = inner(file)
        var sealed = Data(count: Int(have))
        let rc = sealed.withUnsafeMutableBytes { below.pointee.pMethods.pointee.xRead(below, $0.baseAddress, Int32(have), at) }
        guard rc == SQLITE_OK else { return (rc == shortRead ? readFailed : rc, Data()) }
        if let box = try? AES.GCM.SealedBox(combined: sealed), let bytes = try? AES.GCM.open(box, using: state.key, authenticating: state.label(index)) {
            return (SQLITE_OK, bytes)
        }
        return state.forgiving ? (SQLITE_OK, Data(count: Int(have) - extra)) : (readFailed, Data())
    }

    private static func writeSlot(_ file: UnsafeMutablePointer<sqlite3_file>?, _ state: LockedFile, _ index: Int64, _ bytes: Data) -> Int32 {
        guard let sealed = try? AES.GCM.seal(bytes, using: state.key, authenticating: state.label(index)).combined else { return writeFailed }
        let below = inner(file)
        return sealed.withUnsafeBytes { below.pointee.pMethods.pointee.xWrite(below, $0.baseAddress, Int32(sealed.count), index * Int64(slot)) }
    }

    // MARK: Reading and writing

    private static func read(_ file: UnsafeMutablePointer<sqlite3_file>?, _ buffer: UnsafeMutableRawPointer?, _ amount: Int32, _ offset: Int64) -> Int32 {
        guard let state = state(file), let buffer, amount >= 0, offset >= 0 else { return readFailed }
        let (rc, sealed) = sealedSize(file)
        guard rc == SQLITE_OK else { return rc }
        let want = Int(amount)
        var done = 0
        while done < want {
            let at = offset + Int64(done)
            let index = at / Int64(plain), within = Int(at % Int64(plain))
            let count = min(want - done, plain - within)
            var (slotRC, bytes) = readSlot(file, state, index, sealed)
            if slotRC == readFailed, state.role == 1, offset == 0, want <= 100 {
                // SQLite's first look at a database is a peek at the top of its first page, before it knows of the log.
                // When a power cut tore that page while it was copied out of the log, the log still holds it whole:
                // the peek gets "nothing here yet", and SQLite then takes the page from the log. With no log to
                // take it from, the read of the whole page fails as it should.
                (slotRC, bytes) = (SQLITE_OK, Data())
            }
            guard slotRC == SQLITE_OK else { return slotRC }
            let got = max(0, min(count, bytes.count - within))
            if got > 0 {
                bytes.withUnsafeBytes { (buffer + done).copyMemory(from: $0.baseAddress! + within, byteCount: got) }
            }
            if got < count {
                // The file ends here. SQLite wants the rest as zeros, and to be told.
                memset(buffer + done + got, 0, want - done - got)
                return shortRead
            }
            done += count
        }
        return SQLITE_OK
    }

    private static func write(_ file: UnsafeMutablePointer<sqlite3_file>?, _ buffer: UnsafeRawPointer?, _ amount: Int, _ offset: Int64) -> Int32 {
        guard let state = state(file), let buffer, amount >= 0, offset >= 0 else { return writeFailed }
        var (rc, sealed) = sealedSize(file)
        guard rc == SQLITE_OK else { return rc }
        // A write past the end: what lies between is zeros, and every slot before the last has to be whole.
        if offset > plainSize(sealed) {
            rc = fill(file, from: plainSize(sealed), to: offset)
            guard rc == SQLITE_OK else { return rc }
            (rc, sealed) = sealedSize(file)
            guard rc == SQLITE_OK else { return rc }
        }
        var done = 0
        while done < amount {
            let at = offset + Int64(done)
            let index = at / Int64(plain), within = Int(at % Int64(plain))
            let count = min(amount - done, plain - within)
            var bytes: Data
            if within == 0, count == plain {
                bytes = Data(bytes: buffer + done, count: count)
            } else {
                // Part of a slot: take what is there, change that part, seal the slot again.
                let (slotRC, old) = readSlot(file, state, index, sealed)
                guard slotRC == SQLITE_OK else { return slotRC }
                bytes = Data(old)
                if bytes.count < within + count { bytes.append(Data(count: within + count - bytes.count)) }
                bytes.replaceSubrange(within..<(within + count), with: buffer + done, count: count)
            }
            rc = writeSlot(file, state, index, bytes)
            guard rc == SQLITE_OK else { return rc }
            sealed = max(sealed, index * Int64(slot) + Int64(bytes.count + extra))
            done += count
        }
        return SQLITE_OK
    }

    /// Zeros from the file's end up to `end`.
    private static func fill(_ file: UnsafeMutablePointer<sqlite3_file>?, from start: Int64, to end: Int64) -> Int32 {
        let zeros = [UInt8](repeating: 0, count: plain)
        var at = start
        while at < end {
            let count = Int(min(Int64(plain) - at % Int64(plain), end - at))
            let rc = zeros.withUnsafeBytes { write(file, $0.baseAddress, count, at) }
            guard rc == SQLITE_OK else { return rc }
            at += Int64(count)
        }
        return SQLITE_OK
    }

    private static func truncate(_ file: UnsafeMutablePointer<sqlite3_file>?, _ size: Int64) -> Int32 {
        guard let state = state(file), size >= 0 else { return SQLITE_IOERR }
        let (rc, sealed) = sealedSize(file)
        guard rc == SQLITE_OK else { return rc }
        let have = plainSize(sealed)
        if size > have { return fill(file, from: have, to: size) }
        let below = inner(file)
        let index = size / Int64(plain), within = Int(size % Int64(plain))
        if size == have, within != 0 { return SQLITE_OK }
        // Also when the size stays: an end too short to be a slot is cut off.
        if within == 0 { return below.pointee.pMethods.pointee.xTruncate(below, index * Int64(slot)) }
        // The new end is inside a slot: cut the file before that slot, then write the slot's kept part as the new, short last one.
        let (slotRC, old) = readSlot(file, state, index, sealed)
        guard slotRC == SQLITE_OK else { return slotRC }
        let cut = below.pointee.pMethods.pointee.xTruncate(below, index * Int64(slot))
        guard cut == SQLITE_OK else { return cut }
        return writeSlot(file, state, index, Data(old.prefix(within)))
    }
}
