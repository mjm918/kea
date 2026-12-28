import AppKit
import KeaCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Brings history, bookmarks, passwords and cookies over from Chrome, Arc, Dia, Brave, Edge and Safari.
/// Each profile of a Chromium browser can become a Kea desk of its own.
@MainActor
enum BrowserImport {
    struct Source: Identifiable, Hashable {
        let id: String
        let name: String
        /// A Chromium browser's data folder. Nil for Safari.
        let base: URL?
        /// The Keychain item that locks its passwords and cookies.
        let keychain: String?
        var isSafari: Bool { id == "safari" }
    }

    struct Profile: Identifiable, Hashable {
        var id: String { folder }
        let folder: String
        let name: String
    }

    struct Choice {
        var history = true
        var bookmarks = true
        var passwords = true
        var cookies = true
        /// Each profile in a desk of its own, or all into the desk on screen.
        var newDesks = true
    }

    struct Result {
        var pages = 0
        var bookmarks = 0
        var passwords = 0
        var cookies = 0
        var desks: [String] = []
        var problems: [String] = []
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let chromium: [(id: String, name: String, folder: String, keychain: String)] = [
        ("chrome", "Chrome", "Google/Chrome", "Chrome Safe Storage"),
        ("arc", "Arc", "Arc/User Data", "Arc Safe Storage"),
        ("dia", "Dia", "Dia/User Data", "Dia Safe Storage"),
        ("brave", "Brave", "BraveSoftware/Brave-Browser", "Brave Safe Storage"),
        ("edge", "Edge", "Microsoft Edge", "Microsoft Edge Safe Storage"),
        ("vivaldi", "Vivaldi", "Vivaldi", "Vivaldi Safe Storage"),
        ("chromium", "Chromium", "Chromium", "Chromium Safe Storage"),
    ]

    /// The browsers on this Mac that have something to bring. Safari is always there.
    static func found() -> [Source] {
        let support = home.appendingPathComponent("Library/Application Support")
        var out = chromium.compactMap { item -> Source? in
            let base = support.appendingPathComponent(item.folder)
            return ChromiumReader.profiles(in: base).isEmpty ? nil : Source(id: item.id, name: item.name, base: base, keychain: item.keychain)
        }
        out.append(Source(id: "safari", name: "Safari", base: nil, keychain: nil))
        return out
    }

    static func profiles(of source: Source) -> [Profile] {
        guard let base = source.base else { return [Profile(folder: "Safari", name: "Safari")] }
        return ChromiumReader.profiles(in: base).map { Profile(folder: $0.folder, name: $0.name) }
    }

    // MARK: Safari's files

    private static var safariHistory: URL { home.appendingPathComponent("Library/Safari/History.db") }
    private static var safariBookmarks: URL { home.appendingPathComponent("Library/Safari/Bookmarks.plist") }
    private static var safariCookies: [URL] {
        [home.appendingPathComponent("Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies"),
         home.appendingPathComponent("Library/Cookies/Cookies.binarycookies")]
    }

    /// Safari's folder needs Full Disk Access.
    static var safariReadable: Bool { (try? FileHandle(forReadingFrom: safariBookmarks))?.closeFile() != nil }

    static func openFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Running

    static func run(_ source: Source, profiles: [Profile], choice: Choice, progress: @escaping @MainActor (String) -> Void) async -> Result {
        let app = AppModel.shared
        var result = Result()
        // Passwords and cookies are locked with a secret in the Keychain. macOS asks the user once.
        var key: Data?
        if (choice.passwords || choice.cookies), let service = source.keychain {
            progress("Waiting for the Keychain…")
            if let secret = await Task.detached(operation: { secret(service) }).value {
                key = ChromiumCrypto.key(fromSecret: secret)
            } else {
                result.problems.append("Kea was not allowed to use “\(service)”, so passwords and cookies were left out.")
            }
        }
        for (index, profile) in profiles.enumerated() {
            progress(profiles.count > 1 ? "Importing \(profile.name)…" : "Importing…")
            let desk = choice.newDesks ? newDesk(for: profile, of: source, index: index, of: profiles.count) : app.browser.desk.isGhost ? app.desks[0] : app.browser.desk
            if !result.desks.contains(desk.name) { result.desks.append(desk.name) }
            let dir = source.base?.appendingPathComponent(profile.folder)

            if choice.history, let history = app.history {
                let file = dir?.appendingPathComponent("History") ?? safariHistory
                let deskName = desk.name, deskProfile = desk.profile
                let isSafari = source.isSafari
                result.pages += await Task.detached {
                    let visits = isSafari ? SafariReader.history(at: file) : ChromiumReader.history(at: file)
                    return history.importVisits(visits, desk: deskName, profile: deskProfile)
                }.value
            }
            if choice.bookmarks {
                let file = dir?.appendingPathComponent("Bookmarks") ?? safariBookmarks
                let isSafari = source.isSafari
                let marks = await Task.detached { isSafari ? SafariReader.bookmarks(at: file) : ChromiumReader.bookmarks(at: file) }.value
                result.bookmarks += addBookmarks(marks, to: desk, prefix: choice.newDesks ? nil : source.name)
            }
            if choice.passwords, let key, let file = dir?.appendingPathComponent("Login Data") {
                let logins = await Task.detached { ChromiumReader.logins(at: file, key: key) }.value
                if !logins.isEmpty {
                    if await VaultPrompt.ready(reason: "Passwords from \(source.name) go into your vault.") {
                        Vault.shared.add(logins)
                        result.passwords += logins.count
                    } else if !result.problems.contains(where: { $0.hasPrefix("Passwords") }) {
                        result.problems.append("Passwords were left out: the vault stayed locked.")
                    }
                }
            }
            if choice.cookies {
                var cookies: [ImportedCookie] = []
                if let dir, let key {
                    let file = FileManager.default.fileExists(atPath: dir.appendingPathComponent("Network/Cookies").path)
                        ? dir.appendingPathComponent("Network/Cookies") : dir.appendingPathComponent("Cookies")
                    cookies = await Task.detached { ChromiumReader.cookies(at: file, key: key) }.value
                } else if source.isSafari, let file = safariCookies.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                    cookies = await Task.detached { (try? Data(contentsOf: file)).map { SafariReader.cookies($0) } ?? [] }.value
                }
                result.cookies += await setCookies(cookies, in: desk)
            }
        }
        if result.pages > 0 { Task { await SpotlightIndex.shared.indexNow() } }
        app.save()
        return result
    }

    /// Reads a Keychain secret. macOS shows its own prompt the first time.
    nonisolated static func secret(_ service: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func newDesk(for profile: Profile, of source: Source, index: Int, of count: Int) -> Desk {
        let app = AppModel.shared
        let generic = profile.name.isEmpty || profile.name == "Default" || profile.name.hasPrefix("Person ")
            || profile.name.hasPrefix("Profile ") || profile.name == "Safari" || profile.name.hasPrefix("Your ")
        var name = generic ? (count > 1 ? "\(source.name) \(index + 1)" : source.name) : profile.name
        if app.desks.contains(where: { $0.name == name }) { name += " (\(source.name))" }
        return app.addDesk(name: name, symbol: DeskSidebar.symbols[app.desks.count % DeskSidebar.symbols.count])
    }

    /// Bookmarks go into the desk's Saved folders, one folder for each of the browser's. Links already saved are skipped.
    @discardableResult
    static func addBookmarks(_ marks: [ImportedBookmark], to desk: Desk, prefix: String?) -> Int {
        var known = Set(desk.saved.flatMap { $0.links.map(\.url) })
        var added = 0
        var order: [String] = []
        var groups: [String: [SavedLink]] = [:]
        for mark in marks where known.insert(mark.url).inserted {
            let path = mark.folders.isEmpty ? "Bookmarks" : mark.folders.joined(separator: " › ")
            let name = prefix.map { "\($0) › \(path)" } ?? path
            if groups[name] == nil { order.append(name) }
            groups[name, default: []].append(SavedLink(title: mark.title, url: mark.url))
            added += 1
        }
        for name in order {
            if let i = desk.saved.firstIndex(where: { $0.name == name }) { desk.saved[i].links += groups[name]! }
            else { desk.saved.append(SavedFolder(name: name, links: groups[name]!)) }
        }
        return added
    }

    static func setCookies(_ cookies: [ImportedCookie], in desk: Desk) async -> Int {
        let store = desk.dataStore.httpCookieStore
        var count = 0
        for cookie in cookies {
            var properties: [HTTPCookiePropertyKey: Any] = [.domain: cookie.domain, .path: cookie.path.isEmpty ? "/" : cookie.path,
                                                            .name: cookie.name, .value: cookie.value]
            if cookie.secure { properties[.secure] = "TRUE" }
            if let expires = cookie.expires { properties[.expires] = expires } else { properties[.discard] = "TRUE" }
            if cookie.httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if let same = cookie.sameSite { properties[.sameSitePolicy] = same == "strict" ? HTTPCookieStringPolicy.sameSiteStrict : .sameSiteLax }
            guard let made = HTTPCookie(properties: properties) else { continue }
            await store.setCookie(made)
            count += 1
        }
        return count
    }

    // MARK: Files

    static func open() {
        let browser = AppModel.shared.browser
        browser.importOpen = true
        browser.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    static func choosePasswordsFile() {
        let panel = NSOpenPanel()
        panel.message = "Choose a passwords file (.csv) from the Passwords app, Chrome or a password manager."
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importFile(url)
    }

    /// A file another browser exported: passwords (.csv), bookmarks (.html), history (.json), or Safari's whole export (.zip or folder).
    static func chooseFile() {
        let panel = NSOpenPanel()
        panel.message = "Choose a file another browser exported: passwords (.csv), bookmarks (.html), history (.json), or Safari’s export (.zip)."
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.commaSeparatedText, .html, .json, .zip, .folder]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importFile(url)
    }

    static func importFile(_ url: URL) {
        let app = AppModel.shared
        let desk = app.browser.desk.isGhost ? app.desks[0] : app.browser.desk
        var files: [URL] = [url]
        var unzipped: URL?
        if url.pathExtension.lowercased() == "zip" {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-import-" + UUID().uuidString)
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-x", "-k", url.path, folder.path]
            try? ditto.run()
            ditto.waitUntilExit()
            unzipped = folder
            files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
        } else if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            files = (FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
        }
        defer { if let unzipped { try? FileManager.default.removeItem(at: unzipped) } }
        var result = Result()
        for file in files {
            switch file.pathExtension.lowercased() {
            case "csv":
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                let logins = LoginsCSV.parse(text)
                guard !logins.isEmpty, VaultPrompt.readyNow(reason: "Passwords from the file go into your vault.") else { continue }
                Vault.shared.add(logins)
                result.passwords += logins.count
            case "html", "htm":
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                result.bookmarks += addBookmarks(BookmarksHTML.parse(text), to: desk, prefix: "Imported")
            case "json":
                guard let data = try? Data(contentsOf: file), let history = app.history else { continue }
                result.pages += history.importVisits(SafariReader.exportedHistory(data), desk: desk.name, profile: desk.profile)
            default: continue
            }
        }
        app.save()
        let parts = [result.pages > 0 ? "\(result.pages) pages" : nil, result.bookmarks > 0 ? "\(result.bookmarks) bookmarks" : nil,
                     result.passwords > 0 ? "\(result.passwords) passwords" : nil].compactMap { $0 }
        app.toast(parts.isEmpty ? "Found nothing to import in that file" : "Imported \(ListFormatter.localizedString(byJoining: parts))")
    }

    /// For tests: "dia:Default:history,bookmarks" imports without the sheet.
    static func runForTest(_ text: String) async -> String {
        let parts = text.split(separator: ":").map(String.init)
        guard parts.count >= 3, let source = found().first(where: { $0.id == parts[0] }) else { return "no such browser" }
        let profiles = Self.profiles(of: source).filter { parts[1] == "*" || $0.folder == parts[1] }
        let wanted = Set(parts[2].split(separator: ",").map(String.init))
        let choice = Choice(history: wanted.contains("history"), bookmarks: wanted.contains("bookmarks"), passwords: wanted.contains("passwords"),
                            cookies: wanted.contains("cookies"), newDesks: !wanted.contains("here"))
        let r = await run(source, profiles: profiles, choice: choice) { _ in }
        return "pages=\(r.pages) bookmarks=\(r.bookmarks) passwords=\(r.passwords) cookies=\(r.cookies) desks=\(r.desks.count) problems=\(r.problems.count)"
    }
}

/// Import from Another Browser: pick the browser, its profiles and what to bring. A sheet over the dimmed window.
struct ImportSheet: View {
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    @State private var sources: [BrowserImport.Source] = []
    @State private var sourceID = ""
    @State private var profiles: [BrowserImport.Profile] = []
    @State private var chosen: Set<String> = []
    @State private var choice = BrowserImport.Choice()
    @State private var working: String?
    @State private var result: BrowserImport.Result?
    @State private var safariReadable = false

    private var source: BrowserImport.Source? { sources.first { $0.id == sourceID } }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 18) {
            if let result { done(result) } else if let working { busy(working) } else { form }
        }
        .padding(24)
        .frame(width: 500, alignment: .leading)
        .glassBehind(.regular.tint(theme.panel.opacity(0.6)), in: shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 34, y: 16)
        .onAppear {
            sources = BrowserImport.found()
            pick(sources.first { !$0.isSafari }?.id ?? "safari")
        }
        .onKeyPress(.escape) { close(); return .handled }
    }

    @ViewBuilder private var form: some View {
        Text("Import from Another Browser").font(.system(size: 20, weight: .semibold)).foregroundStyle(theme.ink)
        HStack(spacing: 10) {
            Text("Browser").font(theme.font(weight: .semibold)).foregroundStyle(theme.ink)
            Picker("Browser", selection: Binding(get: { sourceID }, set: pick)) {
                ForEach(sources) { Text($0.name).tag($0.id) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
        }

        if let source, !source.isSafari {
            VStack(alignment: .leading, spacing: 8) {
                Text("Profiles").font(theme.font(weight: .semibold)).foregroundStyle(theme.ink)
                ForEach(profiles) { profile in
                    Toggle(profile.name, isOn: Binding(get: { chosen.contains(profile.id) },
                                                       set: { on in if on { chosen.insert(profile.id) } else { chosen.remove(profile.id) } }))
                        .toggleStyle(.checkbox)
                }
                Picker("Put each profile in", selection: $choice.newDesks) {
                    Text("A new desk of its own").tag(true)
                    Text("This desk").tag(false)
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .padding(.top, 4)
            }
        } else if !safariReadable {
            VStack(alignment: .leading, spacing: 8) {
                Text("Kea needs Full Disk Access to read Safari’s history, bookmarks and cookies.")
                    .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Open Full Disk Access…") { BrowserImport.openFullDiskAccess() }.buttonStyle(BarButtonStyle())
                    Button("Check Again") { safariReadable = BrowserImport.safariReadable }.buttonStyle(BarButtonStyle())
                }
                Text("Or, in Safari, choose File › Export Browsing Data to File…, then import that file here.")
                    .font(theme.font(-1)).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            item($choice.history, "History", "Pages you visited, for search and suggestions.")
            item($choice.bookmarks, "Bookmarks", "Into the desk’s Saved folders.")
            if source?.isSafari == true {
                item(.constant(false), "Passwords", "Safari keeps them in the Passwords app. There, choose File › Export All Passwords…, then use Import a File.")
                    .disabled(true)
            } else {
                item($choice.passwords, "Passwords", "Into your encrypted vault. Kea offers them when you click a sign-in box.")
            }
            item($choice.cookies, "Cookies", "So you stay signed in to your sites.")
        }
        .disabled(source?.isSafari == true && !safariReadable)

        if let service = source?.keychain, choice.passwords || choice.cookies {
            Label("macOS will ask to let Kea use “\(service)”. Choose Always Allow.", systemImage: "lock.fill")
                .font(theme.font(-1)).foregroundStyle(theme.ink2)
        }

        HStack {
            Button("Import a File…") { close(); BrowserImport.chooseFile() }
                .buttonStyle(BarButtonStyle())
                .help("Passwords (.csv), bookmarks (.html), history (.json) or Safari’s export (.zip)")
            Spacer()
            Button("Cancel", action: close).buttonStyle(BarButtonStyle()).keyboardShortcut(.cancelAction)
            Button("Import", action: start)
                .buttonStyle(BarButtonStyle(main: true))
                .keyboardShortcut(.defaultAction)
                .disabled(!canImport)
        }
    }

    private var canImport: Bool {
        guard let source else { return false }
        let any = choice.history || choice.bookmarks || choice.cookies || (choice.passwords && !source.isSafari)
        return any && (source.isSafari ? safariReadable : !chosen.isEmpty)
    }

    private func busy(_ text: String) -> some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(theme.ink)
        }
        .frame(maxWidth: .infinity, minHeight: 80)
    }

    @ViewBuilder private func done(_ result: BrowserImport.Result) -> some View {
        Label("Imported from \(source?.name ?? "the browser")", systemImage: "checkmark.circle.fill")
            .font(.system(size: 20, weight: .semibold)).foregroundStyle(theme.ink)
        VStack(alignment: .leading, spacing: 6) {
            line("Pages in history", result.pages, choice.history)
            line("Bookmarks", result.bookmarks, choice.bookmarks)
            line("Passwords", result.passwords, choice.passwords && source?.isSafari != true)
            line("Cookies", result.cookies, choice.cookies)
            if choice.newDesks || source?.isSafari == true {
                Text(result.desks.count == 1 ? "In the desk “\(result.desks[0])”." : "In \(result.desks.count) desks: \(ListFormatter.localizedString(byJoining: result.desks)).")
                    .foregroundStyle(theme.ink2).padding(.top, 4)
            }
            ForEach(result.problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(theme.ink2) }
        }
        HStack {
            Spacer()
            Button("Done", action: close).buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private func line(_ title: String, _ count: Int, _ asked: Bool) -> some View {
        if asked {
            HStack {
                Text(title).foregroundStyle(theme.ink)
                Spacer()
                Text(count.formatted()).monospacedDigit().foregroundStyle(theme.ink2)
            }
        }
    }

    private func item(_ on: Binding<Bool>, _ title: String, _ note: String) -> some View {
        Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(theme.font(weight: .medium)).foregroundStyle(theme.ink)
                Text(note).font(theme.font(-2)).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
    }

    private func pick(_ id: String) {
        sourceID = id
        guard let source else { return }
        profiles = BrowserImport.profiles(of: source)
        chosen = Set(profiles.map(\.id))
        safariReadable = source.isSafari ? BrowserImport.safariReadable : true
        // In Safari, the newest Mac lets nothing but the Passwords app read passwords.
        if source.isSafari { choice.newDesks = true }
    }

    private func start() {
        guard let source else { return }
        let picked = profiles.filter { chosen.contains($0.id) }
        working = "Importing…"
        Task {
            let done = await BrowserImport.run(source, profiles: picked, choice: choice) { working = $0 }
            working = nil
            result = done
        }
    }

    private func close() {
        guard working == nil else { return }
        browser.importOpen = false
    }
}
