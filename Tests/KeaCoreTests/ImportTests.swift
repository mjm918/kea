import Foundation
import SQLite3
import Testing
@testable import KeaCore

@Suite struct ImportTests {
    @Test func chromiumValuesOpenWithTheRightKeyOnly() throws {
        let key = ChromiumCrypto.key(fromSecret: "made-up-secret")
        #expect(key.count == 16)
        let sealed = try #require(ChromiumCrypto.encrypt(Data("hunter2".utf8), key: key))
        #expect(sealed.prefix(3) == Data("v10".utf8))
        #expect(ChromiumCrypto.decrypt(sealed, key: key) == Data("hunter2".utf8))
        let wrong = ChromiumCrypto.key(fromSecret: "other")
        #expect(ChromiumCrypto.decrypt(sealed, key: wrong).flatMap { String(data: $0, encoding: .utf8) } != "hunter2")
        #expect(ChromiumCrypto.decrypt(Data("plain".utf8), key: key) == nil)
    }

    @Test func chromiumTimeStartsIn1601() {
        // 2024-01-01 00:00:00 UTC.
        let micro = Int64((1_704_067_200 + 11_644_473_600) * 1_000_000)
        #expect(ChromiumCrypto.date(micro) == Date(timeIntervalSince1970: 1_704_067_200))
        #expect(ChromiumCrypto.date(0) == nil)
    }

    @Test func readsChromiumFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kea-import-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = ChromiumCrypto.key(fromSecret: "s")
        let soon = Int64((Date().timeIntervalSince1970 + 86_400 + 11_644_473_600) * 1_000_000)
        let past = Int64((Date().timeIntervalSince1970 - 86_400 + 11_644_473_600) * 1_000_000)

        let history = dir.appendingPathComponent("History")
        try sqlite(history, """
            CREATE TABLE urls(id INTEGER PRIMARY KEY, url TEXT, title TEXT);
            CREATE TABLE visits(id INTEGER PRIMARY KEY, url INTEGER, visit_time INTEGER);
            INSERT INTO urls VALUES(1, 'https://example.com/', 'Example'), (2, 'chrome://settings', 'Settings');
            INSERT INTO visits VALUES(1, 1, \(past)), (2, 1, \(soon)), (3, 2, \(past));
            """)
        let visits = ChromiumReader.history(at: history)
        #expect(visits.count == 2)
        #expect(visits.allSatisfy { $0.url == "https://example.com/" && $0.title == "Example" })

        // Version 24 puts a 32-byte hash before the value.
        let cookies = dir.appendingPathComponent("Cookies")
        let sealed = try #require(ChromiumCrypto.encrypt(Data(repeating: 7, count: 32) + Data("abc".utf8), key: key))
        try sqlite(cookies, """
            CREATE TABLE meta(key TEXT, value TEXT); INSERT INTO meta VALUES('version', '24');
            CREATE TABLE cookies(host_key TEXT, name TEXT, value TEXT, encrypted_value BLOB, path TEXT, expires_utc INTEGER,
                is_secure INTEGER, is_httponly INTEGER, samesite INTEGER, has_expires INTEGER);
            INSERT INTO cookies VALUES('.example.com', 'sid', '', x'\(sealed.map { String(format: "%02x", $0) }.joined())', '/', \(soon), 1, 1, 1, 1);
            INSERT INTO cookies VALUES('.example.com', 'old', 'x', x'', '/', \(past), 0, 0, 0, 1);
            """)
        let read = ChromiumReader.cookies(at: cookies, key: key)
        #expect(read.count == 1)
        #expect(read.first?.value == "abc")
        #expect(read.first?.secure == true && read.first?.sameSite == "lax")

        let bookmarks = dir.appendingPathComponent("Bookmarks")
        try Data("""
            {"roots":{"bookmark_bar":{"type":"folder","children":[{"type":"url","name":"Swift","url":"https://swift.org/"},
              {"type":"folder","name":"Dev","children":[{"type":"url","name":"GitHub","url":"https://github.com/"}]}]},
              "other":{"type":"folder","children":[]}}}
            """.utf8).write(to: bookmarks)
        let marks = ChromiumReader.bookmarks(at: bookmarks)
        #expect(marks == [ImportedBookmark(folders: ["Bookmarks Bar"], title: "Swift", url: "https://swift.org/"),
                          ImportedBookmark(folders: ["Bookmarks Bar", "Dev"], title: "GitHub", url: "https://github.com/")])
    }

    @Test func readsSafariCookieFile() {
        // One page holding one cookie, laid out as Safari writes it.
        var cookie = [UInt8](repeating: 0, count: 56)
        func put32(_ value: Int, _ at: Int) { for i in 0..<4 { cookie[at + i] = UInt8((value >> (8 * i)) & 0xff) } }
        let strings: [String] = [".example.com", "sid", "/", "abc"]
        var offset = 56
        var at: [Int] = []
        var tail: [UInt8] = []
        for s in strings { at.append(offset); tail += Array(s.utf8) + [0]; offset += s.utf8.count + 1 }
        put32(56 + tail.count, 0)
        put32(5, 8)
        put32(at[0], 16); put32(at[1], 20); put32(at[2], 24); put32(at[3], 28)
        let expiry = (Date().addingTimeInterval(86_400).timeIntervalSinceReferenceDate).bitPattern
        for i in 0..<8 { cookie[40 + i] = UInt8((expiry >> (8 * UInt64(i))) & 0xff) }
        cookie += tail
        var page: [UInt8] = [0, 0, 1, 0, 1, 0, 0, 0, 12, 0, 0, 0]
        page += cookie + [0, 0, 0, 0]
        let size = page.count
        var file = Array("cook".utf8) + [0, 0, 0, 1]
        file += [UInt8(size >> 24 & 0xff), UInt8(size >> 16 & 0xff), UInt8(size >> 8 & 0xff), UInt8(size & 0xff)]
        file += page
        let read = SafariReader.cookies(Data(file))
        #expect(read.count == 1)
        #expect(read.first?.domain == ".example.com" && read.first?.name == "sid" && read.first?.value == "abc")
        #expect(read.first?.secure == true && read.first?.httpOnly == true)
    }

    @Test func readsPasswordFilesFromAnyBrowser() {
        let apple = "Title,URL,Username,Password,Notes,OTPAuth\nGitHub,https://github.com/,me@x.com,\"p,a\"\"ss\",,\n"
        #expect(LoginsCSV.parse(apple) == [ImportedLogin(url: "https://github.com/", username: "me@x.com", password: "p,a\"ss")])
        let chrome = "name,url,username,password,note\r\nx.com,https://x.com/login,bob,secret,\r\n"
        #expect(LoginsCSV.parse(chrome) == [ImportedLogin(url: "https://x.com/login", username: "bob", password: "secret")])
        #expect(LoginsCSV.parse("a,b\n1,2").isEmpty)
    }

    @Test func readsExportedBookmarksFile() {
        let html = """
            <!DOCTYPE NETSCAPE-Bookmark-file-1><DL><p>
            <DT><H3>Favourites</H3><DL><p>
              <DT><A HREF="https://swift.org/">Swift &amp; more</A>
              <DT><H3>Dev</H3><DL><p><DT><A HREF="https://github.com/" ADD_DATE="1">GitHub</A></DL><p>
            </DL><p>
            <DT><A HREF="https://apple.com/">Apple</A>
            </DL>
            """
        #expect(BookmarksHTML.parse(html) == [
            ImportedBookmark(folders: ["Bookmarks", "Favourites"], title: "Swift & more", url: "https://swift.org/"),
            ImportedBookmark(folders: ["Bookmarks", "Favourites", "Dev"], title: "GitHub", url: "https://github.com/"),
            ImportedBookmark(folders: ["Bookmarks"], title: "Apple", url: "https://apple.com/"),
        ].map { var b = $0; b.folders.removeFirst(); return b })
    }

    @Test func importingHistoryTwiceAddsNothing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kea-history-\(UUID().uuidString)")
        let h = try HistoryStore(path: dir.appendingPathComponent("History.sqlite"))
        let visits = [ImportedVisit(url: "https://a.com/", title: "A", time: Date(timeIntervalSince1970: 1_700_000_000)),
                      ImportedVisit(url: "https://a.com/", title: "A", time: Date(timeIntervalSince1970: 1_700_000_100))]
        #expect(h.importVisits(visits, desk: "Arc") == 2)
        #expect(h.importVisits(visits, desk: "Arc") == 0)
        #expect(h.completions(for: "a.c").first?.visits == 2)
    }

    private func sqlite(_ file: URL, _ sql: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }
}
