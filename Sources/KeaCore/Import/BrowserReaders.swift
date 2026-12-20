import CommonCrypto
import Foundation
import SQLite3

/// What Kea brings over from another browser. Plain values, read from that browser's own files.
public struct ImportedVisit: Sendable, Equatable {
    public var url: String
    public var title: String
    public var time: Date
    public init(url: String, title: String, time: Date) { self.url = url; self.title = title; self.time = time }
}

public struct ImportedBookmark: Sendable, Equatable {
    /// The folders it sits in, outermost first.
    public var folders: [String]
    public var title: String
    public var url: String
    public init(folders: [String], title: String, url: String) { self.folders = folders; self.title = title; self.url = url }
}

public struct ImportedLogin: Sendable, Equatable {
    public var url: String
    public var username: String
    public var password: String
    public init(url: String, username: String, password: String) { self.url = url; self.username = username; self.password = password }
}

public struct ImportedCookie: Sendable, Equatable {
    public var domain: String
    public var name: String
    public var value: String
    public var path: String
    /// Nil: gone when the browser quits.
    public var expires: Date?
    public var secure: Bool
    public var httpOnly: Bool
    /// "lax", "strict", or nil.
    public var sameSite: String?
    public init(domain: String, name: String, value: String, path: String, expires: Date?, secure: Bool, httpOnly: Bool, sameSite: String?) {
        self.domain = domain; self.name = name; self.value = value; self.path = path
        self.expires = expires; self.secure = secure; self.httpOnly = httpOnly; self.sameSite = sameSite
    }
}

// MARK: Chrome, Arc, Dia, Brave, Edge

/// Chromium browsers on a Mac lock passwords and cookies with a key kept in the Keychain
/// ("Chrome Safe Storage" and the like): AES-128-CBC, with the key made from that secret.
public enum ChromiumCrypto {
    public static func key(fromSecret secret: String) -> Data {
        var key = Data(count: kCCKeySizeAES128)
        let salt = Data("saltysalt".utf8)
        let password = Data(secret.utf8)
        _ = key.withUnsafeMutableBytes { keyBytes in
            salt.withUnsafeBytes { saltBytes in
                password.withUnsafeBytes { passwordBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         passwordBytes.baseAddress?.assumingMemoryBound(to: Int8.self), password.count,
                                         saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                         keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), kCCKeySizeAES128)
                }
            }
        }
        return key
    }

    static let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)

    /// Opens a "v10" value. Nil when it is not one, or the key is wrong.
    public static func decrypt(_ blob: Data, key: Data) -> Data? {
        guard blob.count > 3, blob.prefix(3) == Data("v10".utf8) else { return nil }
        return crypt(CCOperation(kCCDecrypt), Data(blob.dropFirst(3)), key: key)
    }

    /// The other way, for tests.
    public static func encrypt(_ plain: Data, key: Data) -> Data? {
        crypt(CCOperation(kCCEncrypt), plain, key: key).map { Data("v10".utf8) + $0 }
    }

    private static func crypt(_ operation: CCOperation, _ input: Data, key: Data) -> Data? {
        var out = Data(count: input.count + kCCBlockSizeAES128)
        let capacity = out.count
        var moved = 0
        let status = out.withUnsafeMutableBytes { outBytes in
            input.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                                inBytes.baseAddress, input.count, outBytes.baseAddress, capacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return out.prefix(moved)
    }

    /// Chromium counts time in microseconds from 1601.
    public static func date(_ micro: Int64) -> Date? {
        guard micro > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(micro) / 1_000_000 - 11_644_473_600)
    }
}

public enum ChromiumReader {
    /// Each visit, newest first, at most `limit`.
    public static func history(at file: URL, limit: Int = 100_000) -> [ImportedVisit] {
        SQLiteCopy.rows(file, """
            SELECT u.url, u.title, v.visit_time FROM visits v JOIN urls u ON u.id = v.url
            WHERE u.url LIKE 'http%' ORDER BY v.visit_time DESC LIMIT \(limit)
            """).compactMap { row in
            guard let url = row[0] as? String, let time = (row[2] as? Int64).flatMap(ChromiumCrypto.date) else { return nil }
            return ImportedVisit(url: url, title: row[1] as? String ?? "", time: time)
        }
    }

    public static func bookmarks(at file: URL) -> [ImportedBookmark] {
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = json["roots"] as? [String: Any] else { return [] }
        var out: [ImportedBookmark] = []
        func walk(_ node: [String: Any], _ path: [String]) {
            if node["type"] as? String == "url", let url = node["url"] as? String, url.hasPrefix("http") {
                out.append(ImportedBookmark(folders: path, title: node["name"] as? String ?? url, url: url))
            }
            for child in node["children"] as? [[String: Any]] ?? [] {
                walk(child, child["type"] as? String == "folder" ? path + [child["name"] as? String ?? "Folder"] : path)
            }
        }
        let names = ["bookmark_bar": "Bookmarks Bar", "other": "Other Bookmarks", "synced": "Mobile Bookmarks"]
        for key in ["bookmark_bar", "other", "synced"] {
            if let root = roots[key] as? [String: Any] { walk(root, [names[key]!]) }
        }
        return out
    }

    public static func logins(at file: URL, key: Data) -> [ImportedLogin] {
        SQLiteCopy.rows(file, "SELECT origin_url, username_value, password_value FROM logins WHERE blacklisted_by_user = 0").compactMap { row in
            guard let url = row[0] as? String, url.hasPrefix("http"), let blob = row[2] as? Data,
                  let plain = ChromiumCrypto.decrypt(blob, key: key), let password = String(data: plain, encoding: .utf8), !password.isEmpty
            else { return nil }
            return ImportedLogin(url: url, username: row[1] as? String ?? "", password: password)
        }
    }

    public static func cookies(at file: URL, key: Data, now: Date = Date()) -> [ImportedCookie] {
        // From version 24 the value starts with a 32-byte hash of the domain.
        let version = SQLiteCopy.rows(file, "SELECT value FROM meta WHERE key = 'version'").first?.first.flatMap { $0 as? String }.flatMap(Int.init) ?? 0
        return SQLiteCopy.rows(file, """
            SELECT host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly, samesite, has_expires FROM cookies
            """).compactMap { row in
            guard let domain = row[0] as? String, let name = row[1] as? String else { return nil }
            var value = row[2] as? String ?? ""
            if value.isEmpty, let blob = row[3] as? Data, !blob.isEmpty {
                guard var plain = ChromiumCrypto.decrypt(blob, key: key) else { return nil }
                if version >= 24, plain.count >= 32 { plain = plain.dropFirst(32) }
                guard let text = String(data: plain, encoding: .utf8) else { return nil }
                value = text
            }
            let expires = (row[9] as? Int64 ?? 0) == 0 ? nil : (row[5] as? Int64).flatMap(ChromiumCrypto.date)
            if let expires, expires < now { return nil }
            let sameSite: String? = switch row[8] as? Int64 { case 1: "lax"; case 2: "strict"; default: nil }
            return ImportedCookie(domain: domain, name: name, value: value, path: row[4] as? String ?? "/", expires: expires,
                                  secure: (row[6] as? Int64 ?? 0) != 0, httpOnly: (row[7] as? Int64 ?? 0) != 0, sameSite: sameSite)
        }
    }

    /// The profiles a Chromium browser keeps, from its "Local State": folder name and the name the user gave it.
    public static func profiles(in base: URL) -> [(folder: String, name: String)] {
        let fm = FileManager.default
        var named: [String: String] = [:]
        if let data = try? Data(contentsOf: base.appendingPathComponent("Local State")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cache = (json["profile"] as? [String: Any])?["info_cache"] as? [String: Any] {
            for (folder, info) in cache { named[folder] = (info as? [String: Any])?["name"] as? String }
        }
        let folders = ((try? fm.contentsOfDirectory(atPath: base.path)) ?? [])
            .filter { $0 == "Default" || $0.hasPrefix("Profile ") }
            .filter { fm.fileExists(atPath: base.appendingPathComponent($0).appendingPathComponent("History").path)
                || fm.fileExists(atPath: base.appendingPathComponent($0).appendingPathComponent("Bookmarks").path) }
        func number(_ folder: String) -> Int { folder == "Default" ? 0 : Int(folder.dropFirst(8)) ?? 999 }
        // Arc keeps a hidden profile of its own, named like "__ARC_SYSTEM_PROFILE".
        return folders.sorted { number($0) < number($1) }.map { ($0, named[$0] ?? $0) }.filter { !$0.1.hasPrefix("__") }
    }
}

// MARK: Safari

public enum SafariReader {
    /// Safari counts time in seconds from 2001.
    public static func date(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    public static func history(at file: URL, limit: Int = 100_000) -> [ImportedVisit] {
        SQLiteCopy.rows(file, """
            SELECT i.url, COALESCE(v.title, ''), v.visit_time FROM history_visits v JOIN history_items i ON i.id = v.history_item
            WHERE i.url LIKE 'http%' ORDER BY v.visit_time DESC LIMIT \(limit)
            """).compactMap { row in
            guard let url = row[0] as? String, let time = row[2] as? Double else { return nil }
            return ImportedVisit(url: url, title: row[1] as? String ?? "", time: date(time))
        }
    }

    public static func bookmarks(at file: URL) -> [ImportedBookmark] {
        guard let data = try? Data(contentsOf: file),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [] }
        var out: [ImportedBookmark] = []
        let names = ["BookmarksBar": "Favourites", "BookmarksMenu": "Bookmarks Menu", "com.apple.ReadingList": "Reading List"]
        func walk(_ node: [String: Any], _ path: [String]) {
            switch node["WebBookmarkType"] as? String {
            case "WebBookmarkTypeLeaf":
                guard let url = node["URLString"] as? String, url.hasPrefix("http") else { return }
                let title = (node["URIDictionary"] as? [String: Any])?["title"] as? String ?? url
                out.append(ImportedBookmark(folders: path, title: title, url: url))
            case "WebBookmarkTypeList":
                for child in node["Children"] as? [[String: Any]] ?? [] {
                    let title = child["Title"] as? String ?? "Folder"
                    let isList = child["WebBookmarkType"] as? String == "WebBookmarkTypeList"
                    walk(child, isList ? path + [names[title] ?? title] : path)
                }
            default: break
            }
        }
        walk(root, [])
        return out
    }

    /// Safari's Cookies.binarycookies: pages of cookies, each with offsets to its strings.
    public static func cookies(_ data: Data, now: Date = Date()) -> [ImportedCookie] {
        let bytes = [UInt8](data)
        func be32(_ at: Int) -> Int { at + 4 <= bytes.count ? Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]) : 0 }
        func le32(_ at: Int) -> Int { at + 4 <= bytes.count ? Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24 : 0 }
        func double(_ at: Int) -> Double {
            guard at + 8 <= bytes.count else { return 0 }
            var raw: UInt64 = 0
            for i in 0..<8 { raw |= UInt64(bytes[at + i]) << (8 * UInt64(i)) }
            return Double(bitPattern: raw)
        }
        func string(_ at: Int) -> String {
            guard at < bytes.count, let end = bytes[at...].firstIndex(of: 0) else { return "" }
            return String(decoding: bytes[at..<end], as: UTF8.self)
        }
        guard bytes.count > 8, Array(bytes[0..<4]) == Array("cook".utf8) else { return [] }
        let pageCount = be32(4)
        guard pageCount > 0, pageCount < 100_000 else { return [] }
        var sizes: [Int] = []
        for i in 0..<pageCount { sizes.append(be32(8 + i * 4)) }
        var page = 8 + pageCount * 4
        var out: [ImportedCookie] = []
        for size in sizes {
            defer { page += size }
            guard page + size <= bytes.count, size > 8 else { continue }
            let count = le32(page + 4)
            guard count < 100_000 else { continue }
            for i in 0..<count {
                let start = page + le32(page + 8 + i * 4)
                guard start + 56 <= page + size else { continue }
                let flags = le32(start + 8)
                let expires = date(double(start + 40))
                if expires < now { continue }
                out.append(ImportedCookie(domain: string(start + le32(start + 16)), name: string(start + le32(start + 20)),
                                          value: string(start + le32(start + 28)), path: string(start + le32(start + 24)),
                                          expires: expires, secure: flags & 1 != 0, httpOnly: flags & 4 != 0, sameSite: nil))
            }
        }
        return out
    }

    /// History.json from Safari's File › Export Browsing Data (Chrome writes the same shape).
    public static func exportedHistory(_ data: Data) -> [ImportedVisit] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["history"] as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let url = item["url"] as? String, url.hasPrefix("http") else { return nil }
            let micro = (item["time_usec"] as? NSNumber)?.doubleValue ?? 0
            return ImportedVisit(url: url, title: item["title"] as? String ?? "", time: Date(timeIntervalSince1970: micro / 1_000_000))
        }
    }
}

// MARK: Files any browser can write

public enum BookmarksHTML {
    /// The bookmarks file every browser exports: <H3> folders, <A HREF> links, <DL> nesting.
    public static func parse(_ html: String) -> [ImportedBookmark] {
        guard let tokens = try? NSRegularExpression(pattern: "<H3[^>]*>(.*?)</H3>|<A\\s[^>]*HREF=\"([^\"]*)\"[^>]*>(.*?)</A>|<DL>|</DL>",
                                                    options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let text = html as NSString
        var path: [String] = []
        var pending: String?
        var out: [ImportedBookmark] = []
        for match in tokens.matches(in: html, range: NSRange(location: 0, length: text.length)) {
            let whole = text.substring(with: match.range).uppercased()
            if match.range(at: 1).location != NSNotFound {
                pending = unescape(text.substring(with: match.range(at: 1)))
            } else if match.range(at: 2).location != NSNotFound {
                let url = unescape(text.substring(with: match.range(at: 2)))
                guard url.hasPrefix("http") else { continue }
                let title = unescape(text.substring(with: match.range(at: 3)))
                out.append(ImportedBookmark(folders: path, title: title.isEmpty ? url : title, url: url))
            } else if whole == "<DL>" {
                if let pending { path.append(pending) }
                else if !path.isEmpty || !out.isEmpty { path.append("Bookmarks") }
                pending = nil
            } else if whole == "</DL>", !path.isEmpty {
                path.removeLast()
            }
        }
        return out
    }

    static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum LoginsCSV {
    /// A passwords file from Apple's Passwords app, Chrome, Arc, Firefox or a password manager. Columns are
    /// found by name: url or website, username or login, password.
    public static func parse(_ text: String) -> [ImportedLogin] {
        let rows = CSV.rows(text)
        guard let header = rows.first?.map({ $0.lowercased().trimmingCharacters(in: .whitespaces) }) else { return [] }
        func column(_ names: [String]) -> Int? { header.firstIndex { names.contains($0) } }
        guard let url = column(["url", "website", "web site", "login_uri", "origin"]),
              let password = column(["password", "login_password"]) else { return [] }
        let user = column(["username", "user name", "login", "login_username", "email", "user"])
        return rows.dropFirst().compactMap { row in
            guard row.count > max(url, password), row[url].hasPrefix("http") || row[url].contains("."), !row[password].isEmpty else { return nil }
            let address = row[url].hasPrefix("http") ? row[url] : "https://" + row[url]
            return ImportedLogin(url: address, username: user.map { row.count > $0 ? row[$0] : "" } ?? "", password: row[password])
        }
    }
}

enum CSV {
    static func rows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var chars = text.makeIterator()
        var next = chars.next()
        while let c = next {
            next = chars.next()
            if quoted {
                if c == "\"" {
                    if next == "\"" { field.append("\""); next = chars.next() } else { quoted = false }
                } else { field.append(c) }
            } else {
                switch c {
                case "\"": quoted = true
                case ",": row.append(field); field = ""
                case "\n", "\r\n", "\r":
                    row.append(field); field = ""
                    if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
                    row = []
                default: field.append(c)
                }
            }
        }
        row.append(field)
        if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
        return rows
    }
}

/// Reads a browser's SQLite file from a copy, so a browser that is open keeps its lock and nothing is changed.
enum SQLiteCopy {
    static func rows(_ file: URL, _ sql: String) -> [[Any?]] {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("kea-import-" + UUID().uuidString)
        defer { try? fm.removeItem(at: folder) }
        guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return [] }
        let copy = folder.appendingPathComponent("db")
        guard (try? fm.copyItem(at: file, to: copy)) != nil else { return [] }
        for suffix in ["-wal", "-shm"] {
            let side = URL(fileURLWithPath: file.path + suffix)
            if fm.fileExists(atPath: side.path) { try? fm.copyItem(at: side, to: URL(fileURLWithPath: copy.path + suffix)) }
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { sqlite3_close(db); return [] }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var out: [[Any?]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [Any?] = []
            for i in 0..<sqlite3_column_count(statement) {
                switch sqlite3_column_type(statement, i) {
                case SQLITE_INTEGER: row.append(sqlite3_column_int64(statement, i))
                case SQLITE_FLOAT: row.append(sqlite3_column_double(statement, i))
                case SQLITE_TEXT: row.append(String(cString: sqlite3_column_text(statement, i)))
                case SQLITE_BLOB:
                    let count = Int(sqlite3_column_bytes(statement, i))
                    row.append(count > 0 ? Data(bytes: sqlite3_column_blob(statement, i), count: count) : Data())
                default: row.append(nil)
                }
            }
            out.append(row)
        }
        return out
    }
}
