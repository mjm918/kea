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

    private var settings: AppSettings { AppModel.shared.settings }
    private var fileURL: URL { AppModel.shared.supportDir.appendingPathComponent("vault.json") }

    /// Reads the sealed file, once. Without one, there is no vault yet.
    func start() {
        guard file == nil, state != .unlocked else { return }
        if let data = try? Data(contentsOf: fileURL), let read = try? JSONDecoder().decode(VaultFile.self, from: data) {
            file = read
            state = .locked
        } else {
            state = .none
        }
        watchForSleep()
    }

    // MARK: Opening and closing

    /// Makes the vault, with what was saved before it in the Keychain.
    func create(password: String) throws {
        let earlier = Self.legacyLogins()
        let made = try VaultCrypto.create(password: password, contents: VaultContents(items: earlier))
        file = made.file
        key = made.key
        contents = VaultContents(items: earlier)
        try writeFile()
        state = .unlocked
        Keychain.write("logins", "")
        legacyChecked = false
        if settings.vaultTouchID, Self.canUseTouchID { keepTouchIDKey() }
        used()
    }

    /// Opens with the master password. False when it is wrong.
    func unlock(password: String) -> Bool {
        start()
        guard let file, let opened = try? VaultCrypto.unwrap(file, password: password), let read = try? VaultCrypto.read(file, key: opened) else { return false }
        key = opened
        contents = read
        state = .unlocked
        if settings.vaultTouchID, Self.canUseTouchID { keepTouchIDKey() }
        used()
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
        used()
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

    private func persist() {
        guard let key, let file, let next = try? VaultCrypto.write(contents, into: file, key: key) else { return }
        self.file = next
        try? writeFile()
        used()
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

    /// The part of a name that belongs to one owner: "github.com", "bbc.co.uk".
    static func base(of host: String) -> String {
        let parts = host.split(separator: ".")
        guard parts.count > 2 else { return host }
        let short = ["co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go"]
        let take = parts[parts.count - 1].count == 2 && short.contains(String(parts[parts.count - 2])) ? 3 : 2
        return parts.suffix(take).joined(separator: ".")
    }

    /// Logins for a page: its own site first, then others of the same owner (accounts.google.com for google.com).
    func logins(for host: String) -> [VaultItem] {
        let site = Self.site(of: host) ?? host
        let base = Self.base(of: site)
        return items.filter { $0.kind == .login && $0.sites.contains { Self.base(of: $0) == base } }
            .sorted { ($0.sites.contains(site) ? 0 : 1, $0.username) < ($1.sites.contains(site) ? 0 : 1, $1.username) }
    }

    var cards: [VaultItem] { items.filter { $0.kind == .card } }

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
