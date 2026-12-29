import AppKit
import CryptoKit
import KeaCore
import LocalAuthentication

/// The password vault: logins, cards and notes, sealed on disk with a key only the master password (or Touch ID)
/// opens. While locked, Kea holds nothing readable; unlocked, the items live in memory only, until it locks again.
@MainActor @Observable
final class Vault {
    static let shared = Vault()

    enum State { case none, locked, unlocked }

    private(set) var state: State = .none
    private(set) var contents = VaultContents()
    var items: [VaultItem] { contents.items }
    /// What was offered last on a page, for test runs.
    var lastOffer = ""

    @ObservationIgnored private var file: VaultFile?
    @ObservationIgnored private var key: SymmetricKey?
    @ObservationIgnored private var lockTask: Task<Void, Never>?
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var passkeySitesNoted: String?

    private var settings: AppSettings { AppModel.shared.settings }
    private var fileURL: URL { AppModel.shared.supportDir.appendingPathComponent("vault.json") }

    /// Reads the sealed file, once. Without one, there is no vault yet.
    func start() {
        guard file == nil, state != .unlocked else { return }
        if let data = try? Data(contentsOf: fileURL), let read = try? JSONDecoder().decode(VaultFile.self, from: data) {
            file = read
            state = .locked
        } else {
            // While the screen is locked, the Mac does not let anyone read the file. That is not "no vault":
            // a new one would take its place. It is read when the person unlocks it.
            state = unreadable ? .locked : .none
        }
        watchForSleep()
    }

    /// The vault is there, but the Mac does not hand it out right now.
    private var unreadable: Bool { FileManager.default.fileExists(atPath: fileURL.path) && (try? Data(contentsOf: fileURL)) == nil }

    // MARK: Opening and closing

    /// Makes the vault, with what was saved before it in the Keychain.
    func create(password: String) throws {
        // Never over one that is there.
        guard !unreadable else { throw CocoaError(.fileWriteFileExists) }
        let earlier = Self.legacyLogins()
        let made = try VaultCrypto.create(password: password, contents: VaultContents(items: earlier))
        file = made.file
        key = made.key
        contents = VaultContents(items: earlier)
        try writeFile()
        SyncModel.lost(["password", "vault"], in: AppModel.shared.supportDir)
        state = .unlocked
        Keychain.write("logins", "")
        legacyChecked = false
        if settings.vaultTouchID, Self.canUseTouchID { keepTouchIDKey() }
        used()
        PDFSignature.moveIntoVault()
        // Passwords from the other Macs may have waited for a vault to go in.
        SyncModel.shared.nudge()
    }

    /// Opens with the master password. False when it is wrong.
    func unlock(password: String) -> Bool {
        start()
        guard let file, let opened = try? VaultCrypto.unwrap(file, password: password), let read = try? VaultCrypto.read(file, key: opened) else { return false }
        key = opened
        contents = read
        state = .unlocked
        notePasskeySites()
        if settings.vaultTouchID, Self.canUseTouchID { keepTouchIDKey() }
        used()
        PDFSignature.moveIntoVault()
        SyncModel.shared.nudge()
        return true
    }

    static var canUseTouchID: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometricsOrCompanion, error: nil)
    }

    /// Touch ID can open it once the master password has, on this Mac.
    var touchIDReady: Bool { settings.vaultTouchID && Self.canUseTouchID && !Keychain.read("vault-key").isEmpty }

    func unlockWithTouchID() async -> Bool {
        start()
        guard touchIDReady, let file else { return false }
        let context = LAContext()
        context.localizedCancelTitle = "Use Master Password"
        guard (try? await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometricsOrCompanion, localizedReason: "unlock your passwords")) == true,
              let raw = Data(base64Encoded: Keychain.read("vault-key")) else { return false }
        let opened = SymmetricKey(data: raw)
        guard let read = try? VaultCrypto.read(file, key: opened) else { return false }
        key = opened
        contents = read
        state = .unlocked
        notePasskeySites()
        used()
        PDFSignature.moveIntoVault()
        SyncModel.shared.nudge()
        return true
    }

    func lock() {
        guard state == .unlocked else { return }
        key = nil
        contents = VaultContents()
        state = .locked
        lockTask?.cancel()
    }

    /// Each use starts the wait before it locks itself again.
    func used() {
        lockTask?.cancel()
        let minutes = settings.vaultLockMinutes
        guard state == .unlocked, minutes > 0 else { return }
        lockTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled else { return }
            self?.lock()
        }
    }

    func setTouchID(_ on: Bool) {
        if on, state == .unlocked { keepTouchIDKey() } else if !on { Keychain.write("vault-key", "") }
    }

    private func keepTouchIDKey() {
        guard let key else { return }
        Keychain.write("vault-key", key.withUnsafeBytes { Data($0) }.base64EncodedString())
    }

    func changeMasterPassword(current: String, to new: String) -> Bool {
        guard let file, let key, (try? VaultCrypto.unwrap(file, password: current)) != nil,
              let next = try? VaultCrypto.rewrap(file, key: key, newPassword: new) else { return false }
        self.file = next
        try? writeFile()
        return true
    }

    private func watchForSleep() {
        guard !watching else { return }
        watching = true
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { if AppModel.shared.settings.vaultLockOnSleep { Vault.shared.lock() } }
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if AppModel.shared.settings.vaultLockOnSleep { Vault.shared.lock() } }
        }
    }

    // MARK: Signature

    /// The signature drawn in the PDF editor, as JSON text. Nil while the vault is locked, or when none is kept.
    var signature: String? { state == .unlocked ? contents.signature : nil }

    /// Keeps the signature (nil forgets it). False when the vault is not open.
    @discardableResult
    func setSignature(_ text: String?) -> Bool {
        guard state == .unlocked else { return false }
        contents.signature = text
        persist()
        return true
    }

    // MARK: Items

    func save(_ item: VaultItem) {
        guard state == .unlocked else { return }
        var item = item
        item.updated = Date()
        if let i = contents.items.firstIndex(where: { $0.id == item.id }) { contents.items[i] = item } else { contents.items.append(item) }
        persist()
    }

    func delete(_ item: VaultItem) {
        contents.items.removeAll { $0.id == item.id }
        persist()
    }

    func neverSave(_ site: String) {
        guard !contents.neverSave.contains(site) else { return }
        contents.neverSave.append(site)
        persist()
    }

    /// Sign-ins from another browser or a file. The same site and name keeps one item, with the newer password.
    @discardableResult
    func add(_ logins: [ImportedLogin]) -> Int {
        guard state == .unlocked else { return 0 }
        var added = 0
        for login in logins {
            guard let site = Self.site(of: login.url) else { continue }
            if let i = contents.items.firstIndex(where: { $0.kind == .login && $0.sites.contains(site) && $0.username == login.username }) {
                contents.items[i].setPassword(login.password)
            } else {
                contents.items.append(.login(name: site, site: site, username: login.username, password: login.password))
                added += 1
            }
        }
        persist()
        return added
    }

    /// What another password manager handed over (see PasswordsImport). Nil while the vault is closed.
    func add(exchanged entries: [ExchangedEntry]) -> CredentialExchange.Result? {
        guard state == .unlocked else { return nil }
        let result = CredentialExchange.merge(entries, into: &contents.items)
        persist()
        return result
    }

    /// Items from another device, as they are: `updated` stays theirs. It does not count as using the vault, so the
    /// vault still locks itself on time.
    /// - Returns: false when nothing could be written (while the screen is locked, the Mac lets nobody). Then
    ///   nothing is taken: an item that is only in memory would look deleted after a restart.
    func take(items: [VaultItem], gone: Set<String>) -> Bool {
        guard state == .unlocked else { return false }
        var next = contents.items.filter { !gone.contains($0.id) }
        for item in items { if let i = next.firstIndex(where: { $0.id == item.id }) { next[i] = item } else { next.append(item) } }
        guard next != contents.items else { return true }
        return take { $0.items = next }
    }

    func take(neverSave: [String], signature: String?) -> Bool {
        guard state == .unlocked else { return false }
        guard Set(neverSave) != Set(contents.neverSave) || signature != contents.signature else { return true }
        return take { $0.neverSave = neverSave; $0.signature = signature }
    }

    private func take(_ change: (inout VaultContents) -> Void) -> Bool {
        let had = contents, hadFile = file, hadWrote = wrote
        change(&contents)
        persist(quiet: true)
        guard !wrote else { return true }
        contents = had
        file = hadFile
        wrote = hadWrote
        return false
    }

    /// The last change reached the disk.
    @ObservationIgnored private(set) var wrote = true

    private func persist(quiet: Bool = false) {
        wrote = false
        guard let key, let file, let next = try? VaultCrypto.write(contents, into: file, key: key) else { return }
        self.file = next
        if (try? writeFile()) != nil { wrote = true }
        notePasskeySites()
        guard !quiet else { return }
        used()
        SyncModel.shared.nudge()
    }

    /// Kea's passkeys by site and id (the id is what a site itself hands out when it asks for a sign-in), kept
    /// where Kea can read them while the vault is locked: in the Keychain, which other apps can't read. A sign-in
    /// Kea has no passkey for then goes straight to the Mac, with no vault to unlock.
    private func notePasskeySites() {
        let lines = Set(contents.items.filter { $0.kind == .passkey }.compactMap { item in item.sites.first.map { $0 + "\t" + item.credentialID + "\t" + (item.desk ?? "") } })
        let sites = lines.sorted().joined(separator: "\n")
        guard sites != passkeySitesNoted else { return }
        if sites.isEmpty, Keychain.read("passkey-sites").isEmpty { passkeySitesNoted = sites; return }
        if Keychain.write("passkey-sites", sites) { passkeySitesNoted = sites }
    }

    /// Whether Kea may have a passkey for this site: any, or one of those the site lists. While locked, from the
    /// list kept in the Keychain (a line from an older Kea has no id, and may be any of them).
    func mayHavePasskey(rpID: String, among ids: [String] = [], in desk: Desk?) -> Bool {
        if state == .unlocked { return passkeys(rpID: rpID, in: desk).contains { ids.isEmpty || ids.contains($0.credentialID) } }
        return passkeySites.contains { line in
            // "site, id, desk". A line from an older Kea has no desk (and the oldest no id): it may be any of them.
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            let owner = parts.count > 2 && !parts[2].isEmpty ? parts[2] : nil
            return parts.first == rpID && (ids.isEmpty || parts.count < 2 || ids.contains(parts[1])) && Self.usable(owner: owner, in: desk)
        }
    }

    private var passkeySites: [String] {
        if passkeySitesNoted == nil { passkeySitesNoted = Keychain.read("passkey-sites") }
        return (passkeySitesNoted ?? "").split(separator: "\n").map(String.init)
    }

    private func writeFile() throws {
        guard let file else { return }
        let data = try JSONEncoder().encode(file)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    // MARK: Finding

    static func site(of url: String) -> String? {
        let text = url.contains("://") ? url : "https://" + url
        guard let host = URL(string: text)?.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The part of a name that belongs to one owner, by the Public Suffix List: "github.com", "bbc.co.uk",
    /// and "alice.github.io", so a login for one github.io site is never offered on another.
    static func base(of host: String) -> String {
        PublicSuffix.registrableDomain(of: host)
    }

    /// Logins for a page: its own site first, then others of the same owner (accounts.google.com for google.com).
    /// With a desk, only the logins offered there.
    func logins(for host: String, in desk: Desk? = nil, anyDesk: Bool = true) -> [VaultItem] {
        let site = Self.site(of: host) ?? host
        let base = Self.base(of: site)
        return items.filter { $0.kind == .login && $0.sites.contains { Self.base(of: $0) == base } && (anyDesk || Self.usable($0, in: desk)) }
            .sorted { ($0.sites.contains(site) ? 0 : 1, $0.username) < ($1.sites.contains(site) ? 0 : 1, $1.username) }
    }

    var cards: [VaultItem] { items.filter { $0.kind == .card } }

    /// Whether an item is offered in a desk: items for every desk always are, items for one desk only there.
    /// An item whose desk is gone counts as for every desk, so nothing is lost with a desk.
    static func usable(_ item: VaultItem, in desk: Desk?) -> Bool { usable(owner: item.desk, in: desk) }

    static func usable(owner: String?, in desk: Desk?) -> Bool {
        guard let owner else { return true }
        if let desk, !desk.isGhost, owner == desk.id { return true }
        return !AppModel.shared.desks.contains { $0.id == owner && !$0.isGhost }
    }

    func cards(in desk: Desk?) -> [VaultItem] { cards.filter { Self.usable($0, in: desk) } }

    func addresses(in desk: Desk?) -> [VaultItem] {
        items.filter { $0.kind == .address && Self.usable($0, in: desk) }
            .sorted { ($0.favourite ? 0 : 1, $0.name.lowercased()) < ($1.favourite ? 0 : 1, $1.name.lowercased()) }
    }

    /// Passkeys a page on `host` may use: for its site id, or a parent of it.
    func passkeys(rpID: String) -> [VaultItem] {
        items.filter { $0.kind == .passkey && $0.sites.first == rpID }.sorted { $0.username < $1.username }
    }

    /// The site's passkeys this desk may use: one kept for another desk is left out, like a password is.
    func passkeys(rpID: String, in desk: Desk?) -> [VaultItem] { passkeys(rpID: rpID).filter { Self.usable($0, in: desk) } }

    /// Passkeys a page on this host could ask for.
    func passkeys(forHost host: String) -> [VaultItem] {
        items.filter { $0.kind == .passkey && Passkey.allowed(rpID: $0.sites.first ?? "", host: host) }.sorted { $0.username < $1.username }
    }

    /// Whether the vault has this card or address already: the same card number, or the same street and postcode.
    func hasLike(_ item: VaultItem) -> Bool {
        let plain = { (text: String) in text.lowercased().filter { $0.isLetter || $0.isNumber } }
        switch item.kind {
        case .card:
            let digits = item.number.filter(\.isNumber)
            return cards.contains { $0.number.filter(\.isNumber) == digits }
        case .address:
            let key = { (a: VaultItem) in plain(a.streetLines.first ?? "") + "|" + plain(a.postcode) }
            return items.contains { $0.kind == .address && key($0) == key(item) }
        default:
            return false
        }
    }

    /// Passwords that are easy to guess.
    var weak: [VaultItem] { items.filter { $0.kind == .login && !$0.password.isEmpty && PasswordGenerator.strength($0.password) < 2 } }

    /// Passwords used for more than one login.
    var reused: [VaultItem] {
        let logins = items.filter { $0.kind == .login && !$0.password.isEmpty }
        let counts = Dictionary(grouping: logins, by: \.password).filter { $0.value.count > 1 }
        return logins.filter { counts[$0.password] != nil }
    }

    // MARK: The clipboard

    /// Copies a secret, marked so clipboard managers skip it, and takes it off the clipboard after a while.
    func copy(_ text: String, _ what: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let count = board.changeCount
        let seconds = settings.vaultClipboardSeconds
        AppModel.shared.toast(seconds > 0 ? "Copied \(what). It leaves the clipboard in \(seconds) seconds" : "Copied \(what)")
        used()
        guard seconds > 0 else { return }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if board.changeCount == count { board.clearContents() }
        }
    }

    // MARK: Before the vault

    /// Sign-ins kept in the Keychain before the vault existed. They move into the vault when it is made.
    /// Whether sign-ins from before the vault wait to move in. Read once a launch.
    var hasLegacy: Bool {
        if legacyChecked == nil { legacyChecked = !Self.legacyLogins().isEmpty }
        return legacyChecked ?? false
    }
    @ObservationIgnored private var legacyChecked: Bool?

    static func legacyLogins() -> [VaultItem] {
        struct Old: Decodable { var site: String; var username: String; var password: String }
        let text = Keychain.read("logins")
        let old = (try? JSONDecoder().decode([Old].self, from: Data(text.utf8))) ?? []
        return old.map { .login(name: $0.site, site: $0.site, username: $0.username, password: $0.password) }
    }
}

/// Asking for the master password where Kea needs the vault open: importing, saving a sign-in, filling one in.
@MainActor
enum VaultPrompt {
    /// Opens the vault, making it first if there is none. False when the user stops.
    static func ready(reason: String) async -> Bool {
        let vault = Vault.shared
        vault.start()
        switch vault.state {
        case .unlocked: return true
        case .none: return create(reason: reason)
        case .locked:
            if vault.touchIDReady, await vault.unlockWithTouchID() { return true }
            return unlock(reason: reason)
        }
    }

    /// The same, without waiting for Touch ID: for code that cannot wait.
    static func readyNow(reason: String) -> Bool {
        let vault = Vault.shared
        vault.start()
        switch vault.state {
        case .unlocked: return true
        case .none: return create(reason: reason)
        case .locked: return unlock(reason: reason)
        }
    }

    static func unlock(reason: String) -> Bool {
        var wrong = false
        while true {
            let alert = NSAlert()
            alert.messageText = "Unlock Kea Passwords"
            alert.informativeText = wrong ? "That master password is not right. Try again." : reason
            alert.icon = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            field.placeholderString = "Master password"
            alert.accessoryView = field
            alert.addButton(withTitle: "Unlock")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
            if Vault.shared.unlock(password: field.stringValue) { return true }
            wrong = true
        }
    }

    static func create(reason: String) -> Bool {
        var problem: String?
        while true {
            let alert = NSAlert()
            alert.messageText = "Create a Master Password"
            alert.informativeText = (problem.map { $0 + "\n\n" } ?? "") + reason
                + "\n\nIt locks all your passwords. Kea cannot get it back if you forget it."
            alert.icon = NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil)
            let first = NSSecureTextField(frame: NSRect(x: 0, y: 30, width: 260, height: 24))
            first.placeholderString = "Master password (8 or more characters)"
            let second = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            second.placeholderString = "Type it again"
            let stack = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 54))
            stack.addSubview(first)
            stack.addSubview(second)
            alert.accessoryView = stack
            alert.addButton(withTitle: "Create")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = first
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
            if let issue = VaultSetup.problem(first.stringValue, second.stringValue) { problem = issue; continue }
            do {
                try Vault.shared.create(password: first.stringValue)
                return true
            } catch {
                problem = "The vault could not be saved."
            }
        }
    }
}

enum VaultSetup {
    /// Why a new master password will not do, or nil when it will.
    static func problem(_ password: String, _ again: String) -> String? {
        if password.count < 8 { return "Use 8 or more characters." }
        if password != again { return "The two passwords are not the same." }
        if PasswordGenerator.strength(password) < 2 { return "That one is easy to guess. Add more words or characters." }
        return nil
    }
}
