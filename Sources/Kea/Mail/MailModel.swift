import AppKit
import KeaCore
import Observation

/// Mail settings that are the same for every account.
struct MailPrefs: Codable, Equatable {
    /// Remote pictures stay unloaded until you allow a sender, and tracking pixels never load.
    var blockRemote = true
    /// A sign-in code from a mail is offered on the site that sent it.
    var fillCodes = true
    /// A code mail goes to Trash once its code was used.
    var trashUsedCodes = true
    /// What new mail you are told about: "people" (people you write to, and sign-in codes), "all" or "nothing".
    var tellAbout = "people"
    /// While Kea is behind other apps: "banner" (the letter in the Dock and one banner), "dock" or "nothing".
    var whenBehind = "banner"
    /// While Kea is in front: "card" (a card under the Mail button) or "number".
    var whenFront = "card"
    /// One of the Mac's own sounds, or "" for none.
    var sound = ""
    /// The sound also plays while Kea is in front.
    var soundInFront = false
    /// How a list that holds several accounts is cut up: "day" or "account".
    var listGroup = "day"
    /// Rows of three lines ("roomy") or two ("compact").
    var listSize = "roomy"
    /// An open conversation shows its newest mail first. Off: the oldest first, the way it was written.
    var newestFirst = false
    /// Groups the person made by saying what goes in them.
    var groups: [MailGroup] = []
    /// Sorts of mail Kea knows by itself ("receipt") that are taken off the sidebar.
    var kindsHidden: [String] = []
    /// Sorts of mail that are kept out of the inbox lists.
    var kindsOut: [String] = []
    /// What new mail of a sort gets: "always" a notice, or "never" one. Nothing here means as usual.
    var kindNotice: [String: String] = [:]
    /// How long Undo Send waits before the mail really goes.
    var undoSeconds = 8
    /// Summaries, sorting and quick replies, made on this Mac.
    var smartOnMac = true
    /// What outside agents and routines may do with mail: "ask", "allow" (read and draft) or "never".
    var agents = "ask"
    /// Days without an answer before your own question shows under Waiting on Others.
    var waitingDays = 3
    /// Sign-in app IDs the user made with a provider. Empty until they add one.
    var googleClientID = ""
    var microsoftClientID = ""
    var fastmailClientID = ""
    /// Rules written in plain words: what to do with mail as it comes in.
    var rules: [MailRule] = []
    /// Answers you send often, to drop into a mail with one click.
    var replies: [MailSavedReply] = []
    /// Lines to put under a mail, each with its own styles.
    var signatures: [MailSignature] = []
    /// The signature each account starts its mail with: account to signature. No entry means none.
    var signatureOf: [String: String] = [:]
    /// The accounts whose old plain signature was already made a saved one.
    var signaturesMoved: [String] = []
    /// A short card each morning: what came overnight and what waits for you.
    var morningBrief = true
    /// The day the last morning card was made for, so there is one a day.
    var briefDay = ""
    /// The mail from before an account was added is brought in too, in the background. Without it Kea holds
    /// the last two months of a folder, and what came since.
    var keepsOldMail = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blockRemote = try c.decodeIfPresent(Bool.self, forKey: .blockRemote) ?? true
        fillCodes = try c.decodeIfPresent(Bool.self, forKey: .fillCodes) ?? true
        trashUsedCodes = try c.decodeIfPresent(Bool.self, forKey: .trashUsedCodes) ?? true
        // Before there were choices there was one switch: off meant no notices at all.
        let old = try decoder.container(keyedBy: OldKeys.self).decodeIfPresent(Bool.self, forKey: .notify) ?? true
        tellAbout = try c.decodeIfPresent(String.self, forKey: .tellAbout) ?? (old ? "people" : "nothing")
        whenBehind = try c.decodeIfPresent(String.self, forKey: .whenBehind) ?? "banner"
        whenFront = try c.decodeIfPresent(String.self, forKey: .whenFront) ?? "card"
        sound = try c.decodeIfPresent(String.self, forKey: .sound) ?? ""
        soundInFront = try c.decodeIfPresent(Bool.self, forKey: .soundInFront) ?? false
        listGroup = try c.decodeIfPresent(String.self, forKey: .listGroup) ?? "day"
        listSize = try c.decodeIfPresent(String.self, forKey: .listSize) ?? "roomy"
        newestFirst = try c.decodeIfPresent(Bool.self, forKey: .newestFirst) ?? false
        groups = try c.decodeIfPresent([MailGroup].self, forKey: .groups) ?? []
        kindsHidden = try c.decodeIfPresent([String].self, forKey: .kindsHidden) ?? []
        kindsOut = try c.decodeIfPresent([String].self, forKey: .kindsOut) ?? []
        kindNotice = try c.decodeIfPresent([String: String].self, forKey: .kindNotice) ?? [:]
        undoSeconds = try c.decodeIfPresent(Int.self, forKey: .undoSeconds) ?? 8
        smartOnMac = try c.decodeIfPresent(Bool.self, forKey: .smartOnMac) ?? true
        agents = try c.decodeIfPresent(String.self, forKey: .agents) ?? "ask"
        waitingDays = try c.decodeIfPresent(Int.self, forKey: .waitingDays) ?? 3
        keepsOldMail = try c.decodeIfPresent(Bool.self, forKey: .keepsOldMail) ?? true
        googleClientID = try c.decodeIfPresent(String.self, forKey: .googleClientID) ?? ""
        microsoftClientID = try c.decodeIfPresent(String.self, forKey: .microsoftClientID) ?? ""
        fastmailClientID = try c.decodeIfPresent(String.self, forKey: .fastmailClientID) ?? ""
        rules = ((try? c.decodeIfPresent([MailRule].self, forKey: .rules)) ?? nil) ?? []
        replies = ((try? c.decodeIfPresent([MailSavedReply].self, forKey: .replies)) ?? nil) ?? []
        signatures = ((try? c.decodeIfPresent([MailSignature].self, forKey: .signatures)) ?? nil) ?? []
        signatureOf = ((try? c.decodeIfPresent([String: String].self, forKey: .signatureOf)) ?? nil) ?? [:]
        signaturesMoved = ((try? c.decodeIfPresent([String].self, forKey: .signaturesMoved)) ?? nil) ?? []
        morningBrief = try c.decodeIfPresent(Bool.self, forKey: .morningBrief) ?? true
        briefDay = try c.decodeIfPresent(String.self, forKey: .briefDay) ?? ""
    }

    private enum OldKeys: String, CodingKey { case notify }
}

/// A list you can pick in the Mail sidebar.
/// A way to narrow the list on screen.
enum MailFilter: String, CaseIterable, Sendable {
    case all, unread, files, people

    /// The row in the filter menu.
    var title: String {
        switch self {
        case .all: "All Mail"
        case .unread: "Unread Only"
        case .files: "With Files"
        case .people: "From People Only"
        }
    }

    /// What the list says while the filter is on.
    var words: String {
        switch self {
        case .all: ""
        case .unread: "Unread only"
        case .files: "With files only"
        case .people: "From people only"
        }
    }
}

enum MailPlace: Hashable, Sendable {
    case inbox(String?)
    case needsReply, waiting, snoozed, sendLater, followUps
    case kind(String)
    /// A group the person made, by its id.
    case group(String)
    case role(String)
    case folder(account: String, path: String)
    case screener, screenedOut
    case search

    @MainActor var title: String {
        switch self {
        case .inbox(nil): "All Inboxes"
        case .inbox(let id?): MailModel.shared.account(id)?.name ?? "Inbox"
        case .needsReply: "Needs Reply"
        case .waiting: "Waiting on Others"
        case .snoozed: "Snoozed"
        case .sendLater: "Send Later"
        case .followUps: "Follow-ups"
        case .kind("person"): "People"
        case .kind("receipt"): "Receipts"
        case .kind("travel"): "Travel"
        case .kind("newsletter"): "Newsletters"
        case .kind("code"): "Codes and Sign-ins"
        case .kind("notification"): "Notifications"
        case .kind("promotion"): "Offers"
        case .kind(let other): other.capitalized
        case .group(let id): MailModel.shared.group(id)?.name ?? "Group"
        case .role("drafts"): "Drafts"
        case .role("sent"): "Sent"
        case .role("archive"): "Archive"
        case .role("trash"): "Trash"
        case .role("junk"): "Junk"
        case .role(let other): other.capitalized
        case .folder(_, let path): path
        case .screener: "New Senders"
        case .screenedOut: "Screened Out"
        case .search: "Search"
        }
    }

    @MainActor var symbol: String {
        switch self {
        case .inbox(nil): "tray.2.fill"
        case .inbox(let id?): Symbol.filled(MailModel.shared.desk(of: id)?.symbol ?? "tray")
        case .needsReply: "arrowshape.turn.up.left.fill"
        case .waiting: "hourglass"
        case .snoozed: "moon.fill"
        case .sendLater: "clock.fill"
        case .followUps: "bell.badge.fill"
        case .kind("person"): "person.fill"
        case .kind("receipt"): "doc.text.fill"
        case .kind("travel"): "airplane"
        case .kind("newsletter"): "newspaper.fill"
        case .kind("code"): "key.fill"
        case .kind("notification"): "bell.fill"
        case .kind: "tag.fill"
        case .group(let id): MailModel.shared.group(id)?.symbol ?? "tray.full.fill"
        case .role("drafts"): "doc.fill"
        case .role("sent"): "paperplane.fill"
        case .role("archive"): "archivebox.fill"
        case .role("trash"): "trash.fill"
        case .role("junk"): "xmark.bin.fill"
        case .role: "folder.fill"
        case .folder: "folder.fill"
        case .screener: "person.fill.questionmark"
        case .screenedOut: "person.fill.xmark"
        case .search: "magnifyingglass"
        }
    }
}

/// How an account is doing.
enum MailHealth: Equatable {
    case fine
    case working
    /// Could not reach the server. Mail already here still shows.
    case offline(String)
    /// The server refused the sign-in: the password or the sign-in must be given again.
    case signIn(String)
}

/// Why the mail saved on this Mac is shut.
enum MailLockProblem: Equatable {
    /// The Mac's Keychain did not hand over the key.
    case keychain
    /// The key is there, but the saved mail does not open.
    case files

    var title: String { self == .keychain ? "Mail is still locked" : "Saved mail could not be opened" }

    var text: String {
        switch self {
        case .keychain: "The mail saved on this Mac is locked with a key in the Mac’s Keychain, and the Keychain did not hand it over. Nothing was changed. Unlock the Keychain, then try again."
        case .files: "The mail saved on this Mac could not be read. Your mail is still with your mail provider: Start Fresh fetches it again. Snoozes and mail waiting in Send Later on this Mac are not fetched."
        }
    }
}

/// Kea Mail: every account's mail in one place beside the desks.
@MainActor @Observable
final class MailModel {
    static let shared = MailModel()

    private(set) var accounts: [MailAccount] = [] { didSet { if accounts.map(\.id) != oldValue.map(\.id) { onAccountsChange?() } } }
    var prefs = MailPrefs() { didSet { if prefs != oldValue { saveFile() } } }
    /// Off while the Mail plugin is turned off: no place beside the desks, no fetching.
    var enabled = false
    /// The plugin shows its sidebar section only when there is an account.
    @ObservationIgnored var onAccountsChange: (() -> Void)?

    /// The list on screen.
    var place: MailPlace = .inbox(nil) { didSet { if place != oldValue { openID = nil; composer = nil; selection = []; reload() } } }
    private(set) var threads: [MailThreadRow] = []
    /// Conversations picked with ⌘-click, ⇧-click or ⌘A, by row id. Empty: what you do is about the open one.
    var selection: Set<String> = []
    /// Where a ⇧-click run starts, and where ⇧↑ and ⇧↓ have got to.
    @ObservationIgnored var anchorID: String?
    @ObservationIgnored var cursorID: String?
    /// The last thing done to conversations, while Undo can still take it back.
    var done: MailDone?
    @ObservationIgnored var doneTask: Task<Void, Never>?
    /// How the search on screen was read, for the line over its results.
    var found: MailFound?
    /// The plan a model read the typed words into. Nil: the words are searched as they were typed.
    @ObservationIgnored var findPlan: MailFindPlan?
    /// What a model made of the searches typed lately, so the same words are not read twice. Nil inside: it could
    /// make nothing of them.
    @ObservationIgnored var findReads: [String: MailFindPlan?] = [:]
    /// The words a model is reading this very moment.
    @ObservationIgnored var findReading: String?
    /// Conversations in a search's list that say it another way and do not hold its words: shown after the others.
    var closeIDs: Set<String> = []
    /// Conversations in the inbox that wait for your answer: shown first.
    private(set) var needsReply: Set<String> = []
    /// The conversation open in the reader, by its row id.
    var openID: String? { didSet { if openID != oldValue { loadOpen() } } }
    private(set) var messages: [MailRow] = []
    /// What was read out of each mail's source, by row id.
    private(set) var bodies: [Int64: MailBody] = [:]
    /// Mail shown in full in the reader. The others are one line each.
    var expanded: Set<Int64> = []
    private(set) var counts: [MailPlace: Int] = [:]
    /// Unread conversations in every inbox, for the number on the Mail icon.
    private(set) var unread = 0
    /// When each account's server last answered a check for new mail.
    private(set) var checked: [String: Date] = [:]
    private(set) var screenerCount = 0
    var searchText = "" { didSet { if searchText != oldValue { searchChanged() } } }
    /// Narrows the list on screen. It stays on from list to list until it is turned off, and the list says so.
    var filter = MailFilter.all { didSet { if filter != oldValue { reload() } } }
    /// ⇧⌘U: the unread filter, on or off.
    var unreadOnly: Bool {
        get { filter == .unread }
        set { filter = newValue ? .unread : .all }
    }
    /// The account to show opened in Settings › Mail, when "Edit Account…" was picked in the sidebar.
    var editing: String?
    /// How many conversations the list on screen holds before the filter narrows it.
    private(set) var unfiltered = 0
    /// Sent also holds the mails a mail service sent for you when you pressed its Unsubscribe button. They are
    /// left out of the list, and the list says so, until you ask to see them.
    var showsUnsubscribes = false { didSet { if showsUnsubscribes != oldValue { reload() } } }
    /// How many such mails Sent holds.
    private(set) var unsubscribes = 0
    /// Lists that were asked to stop, by `MailLeave.key`.
    var leaving: [String: MailLeave] = [:]
    /// The message being written, in the reader's place.
    var composer: MailComposer?
    private(set) var outbox: [MailOutgoing] = []
    /// Drafts kept on this Mac only: what you were writing when you closed the composer.
    var localDrafts: [MailOutgoing] { outbox.filter { $0.state == "draft" } }
    /// The mail that was sent a moment ago and can still be taken back.
    private(set) var undoable: MailOutgoing?
    private(set) var health: [String: MailHealth] = [:]
    /// The card for adding an account (or signing one in again), while it is open.
    var adding: MailAddModel?
    /// Goes up by one each time the search field should take the typing focus (⌘F).
    var searchFocus = 0
    /// Goes up by one each time the list should take the keys again.
    var listFocus = 0
    /// Goes up by one each time the short reply field should take the typing focus.
    var replyFocus = 0
    /// Goes up when ⌃⌘Z asks for the snooze date picker.
    var snoozeAsk = 0
    /// Senders whose remote pictures are shown for this one look at a mail.
    var picturesOnce: Set<Int64> = []
    /// Reminders for mail you sent: the ones without an answer first.
    var followUps: [MailFollowUp] = []
    /// The morning card over the inbox. Nil when there is none to show.
    var brief: MailBrief?
    /// Goes up when an invite was answered, so its card shows the answer.
    var inviteStamp = 0
    /// New mail a rule told to keep still, or to always speak up.
    @ObservationIgnored var ruleQuiet: Set<Int64> = []
    @ObservationIgnored var ruleLoud: Set<Int64> = []
    @ObservationIgnored var extraBeat = 0

    @ObservationIgnored private(set) var store: MailStore
    /// Why the mail saved on this Mac cannot be read right now. Nil when all is well.
    private(set) var lockProblem: MailLockProblem?
    @ObservationIgnored private var sessions: [String: any MailServing] = [:]
    @ObservationIgnored private var beforeSearch: MailPlace = .inbox(nil)
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var wakeWatch: NSObjectProtocol?
    @ObservationIgnored private var loading: Set<Int64> = []

    private var app: AppModel { AppModel.shared }
    var folder: URL { app.supportDir.appendingPathComponent("Mail", isDirectory: true) }
    private var file: URL { folder.appendingPathComponent("accounts.json") }

    private struct Saved: Codable {
        var accounts: [MailAccount] = []
        var prefs = MailPrefs()
    }

    private init() {
        let folder = AppModel.shared.supportDir.appendingPathComponent("Mail", isDirectory: true)
        (store, lockProblem) = Self.unlock(folder)
    }

    // MARK: The lock

    /// The key that locks the mail saved on this Mac, by its name in the Mac's Keychain. Like the mail passwords
    /// it stays out of Kea's own vault: mail is fetched in the background, while the vault may be shut.
    private static let keyName = "mail-store-key"

    /// Gets the key from the Keychain (making one the first time) and opens the mail saved on this Mac with it.
    private static func unlock(_ folder: URL) -> (MailStore, MailLockProblem?) {
        let key: Data
        switch Keychain.readKey(keyName) {
        case .found(let found): key = found
        case .failed:
            // Nothing is touched: the key may be there, behind a Keychain that is locked for now.
            return (MailStore(folder: folder, key: nil), .keychain)
        case .missing:
            let made = MailSeal.newKey()
            guard Keychain.addKey(keyName, made, label: "Kea: key for saved mail") else { return (MailStore(folder: folder, key: nil), .keychain) }
            // Mail locked with a key that is gone can never be opened again. It moves out of the way.
            if MailStore.exists(in: folder) { MailStore.setAside(in: folder) }
            key = made
        }
        var store = MailStore(folder: folder, key: key)
        if !store.isOpen, !MailStore.keyFits(key, in: folder) {
            // Locked with another key (files copied over from another Mac, say). The mail comes from the servers again.
            MailStore.setAside(in: folder)
            store = MailStore(folder: folder, key: key)
        }
        return (store, store.isOpen ? nil : .files)
    }

    /// Tries once more to open the saved mail.
    /// - Parameter startFresh: give up on what is saved here and fetch everything from the servers again.
    func unlockAgain(startFresh: Bool = false) {
        guard let problem = lockProblem else { return }
        if startFresh, problem == .files {
            MailStore.setAside(in: folder)
            SyncModel.lost(["mailsort", "mailread", "mailsent"], in: app.supportDir)
        }
        (store, lockProblem) = Self.unlock(folder)
        if lockProblem == nil, started { begin() }
    }

    #if DEBUG
    /// For looking at the screen a lock problem shows.
    func debugShow(_ problem: MailLockProblem?) { lockProblem = problem }
    #endif

    // MARK: Start and accounts

    /// Reads the saved accounts and starts keeping their mail fresh. Called once the app is up.
    func start() {
        guard !started else { return }
        started = true
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            accounts = saved.accounts
            prefs = saved.prefs
        } else { SyncModel.lost(["mail", "mailsettings"], in: app.supportDir) }
        moveOldSignatures()
        syncPins()
        MailNotices.start()
        MailActions.clearOpened()
        MailTouch.watch()
        // With the saved mail shut there is nowhere to put mail: wait for the lock to open.
        guard store.isOpen else { return }
        begin()
    }

    /// Starts the fetching, once the saved mail is open.
    private func begin() {
        // A mail that was on its way out when Kea last quit may or may not have gone: it is never sent
        // twice by itself. It waits in Send Later, marked, for you to send again or delete.
        for out in store.outbox() where out.state == "sending" {
            store.setOutgoing(id: out.id, state: "failed", error: "Kea quit while this was being sent. Check Sent before you send it again.")
        }
        for account in accounts { connect(account) }
        startGroups()
        MailIndexing.shared.kick()
        reload()
        // Mail an older Kea took for sign-in mail is sorted again, once, away from the screen's work.
        let store = store, own = ownAddresses
        let trusted = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.trustedServers) })
        Task.detached(priority: .utility) { [weak self] in
            guard store.sortCodesAgain(own: own, trusted: { trusted[$0] ?? [] }) > 0 else { return }
            await self?.reload()
        }
        ticker = Task { [weak self] in
            var beats = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.tick()
                beats += 1
                // A safety net under the live connection: ask every quarter hour anyway.
                if beats % 900 == 0 { self?.refresh() }
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        wakeWatch = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.kick() }
        }
    }

    /// Stops fetching, for when the Mail plugin is turned off. The mail already on this Mac stays.
    func stop() {
        guard started else { return }
        started = false
        ticker?.cancel()
        ticker = nil
        if let wakeWatch { NSWorkspace.shared.notificationCenter.removeObserver(wakeWatch) }
        wakeWatch = nil
        settleDone()
        let old = sessions
        sessions = [:]
        health = [:]
        for session in old.values { Task { await session.stop() } }
    }

    /// The Mac woke, or the network came back: the old lines are dead, so start new ones.
    func kick() {
        for session in sessions.values { Task { await session.kick() } }
    }

    /// The certificates the accounts trust are the only ones a mail line lets through unasked.
    func syncPins() {
        MailTrust.shared.setPins(accounts.reduce(into: [String: String]()) { all, account in all.merge(account.pinned) { old, _ in old } })
    }

    private func saveFile() {
        guard started else { return }
        syncPins()
        SyncModel.shared.nudge()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(Saved(accounts: accounts, prefs: prefs)) {
            do { try data.write(to: file, options: .atomic); wrote = true } catch { wrote = false }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    /// The last change of the accounts or the mail settings reached the disk.
    @ObservationIgnored private(set) var wrote = true

    /// The accounts are read and being kept fresh.
    var running: Bool { started }

    func account(_ id: String) -> MailAccount? { accounts.first { $0.id == id } }

    /// The desk an account belongs to. Links from its mail open there.
    func desk(of accountID: String) -> Desk? {
        guard let id = account(accountID)?.deskID else { return nil }
        return app.desks.first { $0.id == id }
    }

    var ownAddresses: [String] { accounts.map { $0.address.lowercased() } }

    /// The secret an account signs in with, from the Keychain.
    static func secret(of accountID: String) -> MailSecret {
        let saved = Keychain.read("mail-" + accountID)
        return (try? JSONDecoder().decode(MailSecret.self, from: Data(saved.utf8))) ?? MailSecret()
    }

    static func keep(_ secret: MailSecret, for accountID: String) {
        let text = secret.isEmpty ? "" : (try? JSONEncoder().encode(secret)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        Keychain.write("mail-" + accountID, text)
    }

    func add(_ account: MailAccount, secret: MailSecret) {
        Self.keep(secret, for: account.id)
        store.admit(account: account.id)
        accounts.append(account)
        moveOldSignatures()
        saveFile()
        connect(account)
        reload()
    }

    func update(_ account: MailAccount, secret: MailSecret? = nil) {
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        let old = accounts[index]
        accounts[index] = account
        if let secret { Self.keep(secret, for: account.id) }
        saveFile()
        // Only a change the server would notice needs a new connection.
        var same = old
        same.name = account.name; same.deskID = account.deskID; same.signature = account.signature
        same.claude = account.claude; same.displayName = account.displayName; same.quiet = account.quiet
        if same != account || secret != nil {
            let session = sessions.removeValue(forKey: account.id)
            Task { await session?.stop() }
            connect(account)
        }
        reload()
    }

    func remove(_ account: MailAccount) {
        let session = sessions.removeValue(forKey: account.id)
        Task { await session?.stop() }
        accounts.removeAll { $0.id == account.id }
        prefs.signatureOf[account.id] = nil
        prefs.signaturesMoved.removeAll { $0 == account.id }
        Self.keep(MailSecret(), for: account.id)
        store.forget(account: account.id)
        health[account.id] = nil
        saveFile()
        if case .inbox(account.id?) = place { place = .inbox(nil) }
        reload()
    }

    private func connect(_ account: MailAccount) {
        guard store.isOpen else { return }
        let own = ownAddresses
        let heard: @Sendable (MailChange) -> Void = { [weak self] change in
            Task { @MainActor in self?.heard(change) }
        }
        let secret: MailSession.SecretMaker = { try await MailSignIns.fresh(for: account) }
        let session: any MailServing
        switch account.server {
        case .pop: session = POPSession(account: account, store: store, own: own, secret: secret, link: MailSignIns.link, changed: heard)
        case .jmap: session = JMAPSession(account: account, store: store, own: own, secret: secret, link: MailSignIns.webLink, changed: heard)
        case .imap: session = MailSession(account: account, store: store, own: own, secret: secret, link: MailSignIns.link, changed: heard)
        }
        sessions[account.id] = session
        health[account.id] = .working
        Task { await session.start() }
    }

    func session(_ accountID: String) -> (any MailServing)? { sessions[accountID] }

    /// True for an account whose folders live on this Mac only (POP): reading, flagging and filing its mail
    /// is done here and the server never hears of it.
    func keepsFoldersHere(_ accountID: String) -> Bool { account(accountID)?.isPOP == true }

    /// Asks every server for news now, or one account's.
    func refresh(_ account: String? = nil) {
        for (id, session) in sessions where account == nil || account == id {
            health[id] = .working
            Task { await session.sync() }
        }
    }

    /// Mail just came into an inbox.
    func newMail(_ ids: [Int64], account: String) {
        applyRules(to: ids)
        reload()
        MailBrowserTies.arrived(ids)
        // A model reads new mail first, so Kea tells you about what the mail really is, not what its words look like.
        Task { [weak self] in
            await self?.readNew(ids)
            MailNotices.arrived(ids, account: account)
        }
    }

    #if DEBUG
    /// As if a server told of a change, for tests.
    func debugHeard(_ change: MailChange) { heard(change) }
    #endif

    private func heard(_ change: MailChange) {
        switch change {
        case .lists:
            MailTies.shared.changed()
            reloadSoon()
        case .newMail(let account, let ids):
            newMail(ids, account: account)
        case .status(let account, let status):
            switch status {
            case .idle:
                health[account] = .fine; checked[account] = Date()
                // A visit is over: the slow walk through old mail may go on, if anything of it is left.
                oldSoon()
            case .working: health[account] = .working
            case .offline(let why): health[account] = .offline(why)
            case .signInNeeded(let why): health[account] = .signIn(why)
            }
        case .old:
            oldCame()
        case .body(let id):
            MailIndexing.shared.kick()
            // A mail the reader could not show is read again now that its text is here. One that shows already stays.
            if bodies[id]?.missing != nil {
                bodies[id] = nil
                if messages.contains(where: { $0.id == id }) { loadOpen(keep: true) }
            }
            reloadSoon()
        }
    }

    // MARK: Lists

    func query(for place: MailPlace) -> MailListQuery? {
        switch place {
        case .inbox(let account): .inbox(account: account)
        case .needsReply: .needsReply
        case .waiting: .waiting(olderThan: Double(prefs.waitingDays) * 86400)
        case .snoozed: .snoozed
        case .sendLater, .followUps: nil
        case .kind(let kind): .kind(kind, account: nil)
        case .group(let id): .group(id)
        case .role(let role): .role(role, account: nil)
        case .folder(let account, let path): .mailbox(account: account, path: path)
        case .screener: .screener
        case .screenedOut: .screenedOut
        case .search: findPlan.map { .find($0) } ?? .search(searchText)  // the list itself is made by `searchRows`
        }
    }

    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    /// Goes up with every refresh done at once: a quiet refresh that was under way then is thrown away.
    @ObservationIgnored private var reloadTurn = 0
    /// The quiet refresh is reading the store, and something changed in the store since that read began.
    @ObservationIgnored private var reloadReading = false
    @ObservationIgnored private var reloadAgain = false
    /// What the inbox looked like when the groups last took in new mail.
    @ObservationIgnored var groupStamp = ""
    /// The Mac's model is being asked which mail fits a group.
    @ObservationIgnored var judging: Task<Void, Never>?
    /// A model is reading mail to sort it.
    @ObservationIgnored var sorting: Task<Void, Never>?
    /// The mail a model reads this very moment, so nobody reads it twice.
    @ObservationIgnored var sortReading: Set<Int64> = []
    /// Mail you sorted by hand, kept between readings: what a model learns your taste from.
    @ObservationIgnored var sortExamples: [MailRow]?
    /// Old mail is being brought in, a step at a time.
    @ObservationIgnored var oldFetching: Task<Void, Never>?
    /// One look at the lists, a while after old mail came in.
    @ObservationIgnored var oldReload: Task<Void, Never>?
    /// One more try, a while after a server could not be asked.
    @ObservationIgnored var oldRetry: Task<Void, Never>?
    /// What the fetch of old mail is doing, for the line in Settings.
    var oldState = MailOldState.done
    /// How much mail is here and how far back it goes, as of a moment ago.
    var oldHeld = MailOldHeld()
    /// How much mail still waits for a model, while one reads.
    var sortLeft = 0
    /// Goes up when a model said something about a mail, so the line that shows it is read again.
    var sortStamp = 0
    /// The reader rests until then, after the model failed again and again.
    @ObservationIgnored var sortRestUntil = Date.distantPast
    /// Goes up when a rule for a sender changes, so the list of them is read again.
    var senderKindsStamp = 0
    /// The card for making or changing a group, while it is open.
    var grouping: MailGroupDraft?

    /// Changes that nobody asked for by hand (a sync filling in bodies, old mail coming in, a model sorting)
    /// show in the lists a moment later, all at once. The store is read away from the screen's work, and only
    /// what really changed is given to the views: with a great deal of mail a read takes long enough to feel.
    func reloadSoon() {
        guard reloadTask == nil else {
            // The store is being read right now: what changed after that would be missed. Read once more after.
            if reloadReading { reloadAgain = true }
            return
        }
        reloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            // Not in the middle of a scroll or of typing: the list would stutter under the hand.
            var waited = 0
            while MailTouch.justNow, waited < 25 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                waited += 1
            }
            guard !Task.isCancelled, let self else { return }
            guard self.place != .search else {
                self.reloadTask = nil
                self.reload()
                return
            }
            let ask = self.listAsk(), store = self.store, turn = self.reloadTurn
            self.reloadReading = true
            self.reloadAgain = false
            let answer = await Task.detached(priority: .userInitiated) { MailModel.read(ask, store: store, rows: nil) }.value
            // Cancelled: a reload by hand took over, and has set these straight already.
            guard !Task.isCancelled else { return }
            let again = self.reloadAgain
            self.reloadReading = false
            self.reloadAgain = false
            self.reloadTask = nil
            // Something was done by hand meanwhile, or another list is shown: what was read is old.
            guard turn == self.reloadTurn, ask == self.listAsk() else {
                self.reloadSoon()
                return
            }
            self.groupNewMail()
            self.apply(answer)
            if again { self.reloadSoon() }
        }
    }

    /// What a refresh of the lists asks the store.
    struct ListAsk: Equatable, Sendable {
        var place: MailPlace
        var query: MailListQuery?
        var filter: MailFilter
        var showsUnsubscribes: Bool
        var accounts: [String]
        var groups: [String]
        var waitingDays: Int
        var undoSeconds: Int
        var openID: String?
        var withTrash: Bool
    }

    /// What it gets back.
    struct ListAnswer: Sendable {
        var outbox: [MailOutgoing] = []
        var threads: [MailThreadRow] = []
        var unfiltered = 0
        var unsubscribes = 0
        var needsReply: Set<String> = []
        var counts: [MailPlace: Int] = [:]
        var followUps: [MailFollowUp] = []
        var screenerCount = 0
        /// The mails of the open conversation.
        var open: [MailRow]?
    }

    private func listAsk() -> ListAsk {
        ListAsk(place: place, query: query(for: place), filter: filter, showsUnsubscribes: showsUnsubscribes, accounts: accounts.map(\.id),
                groups: prefs.groups.map(\.id), waitingDays: prefs.waitingDays, undoSeconds: prefs.undoSeconds, openID: openID,
                withTrash: place == .role("trash") || place == .role("junk"))
    }

    /// Reads the lists. Nothing here touches the model: it can run on any thread.
    /// - Parameter rows: the list itself when it was made another way (a search).
    nonisolated static func read(_ ask: ListAsk, store: MailStore, rows given: [MailThreadRow]?) -> ListAnswer {
        var answer = ListAnswer()
        answer.outbox = store.outbox()
        if let query = ask.query {
            var rows = given ?? store.threads(query, limit: 400)
            if ask.place == .role("sent") {
                let asks: (MailThreadRow) -> Bool = { $0.count == 1 && MailUnsubscribe.isRequest($0.latest) }
                answer.unsubscribes = rows.filter(asks).count
                if !ask.showsUnsubscribes { rows.removeAll(where: asks) }
            }
            answer.unfiltered = rows.count
            switch ask.filter {
            case .all: break
            case .unread: rows = rows.filter { $0.unread > 0 }
            case .files: rows = rows.filter(\.hasAttachments)
            case .people: rows = rows.filter { $0.latest.kind == "person" }
            }
            answer.threads = rows
        }
        if case .inbox = ask.place { answer.needsReply = Set(store.threads(.needsReply, limit: 100).map(\.id)) }
        var next: [MailPlace: Int] = [:]
        // One look at the unread mail gives the number for every inbox.
        let unreadIn = store.unreadInboxes()
        next[.inbox(nil)] = unreadIn.values.reduce(0, +)
        for account in ask.accounts { next[.inbox(account)] = unreadIn[account] ?? 0 }
        next[.needsReply] = store.count(.needsReply)
        next[.waiting] = store.count(.waiting(olderThan: Double(ask.waitingDays) * 86400))
        next[.snoozed] = store.count(.snoozed)
        next[.sendLater] = answer.outbox.filter { $0.state != "draft" && ($0.sendAt.timeIntervalSinceNow > Double(ask.undoSeconds) + 1 || $0.state == "failed") }.count
        answer.followUps = store.followUps()
        next[.followUps] = answer.followUps.filter(\.isDue).count
        next[.kind("newsletter")] = store.count(.kind("newsletter", account: nil), unreadOnly: true)
        for group in ask.groups { next[.group(group)] = store.count(.group(group), unreadOnly: true) }
        next[.role("drafts")] = store.count(.role("drafts", account: nil)) + answer.outbox.filter { $0.state == "draft" }.count
        answer.counts = next
        answer.screenerCount = store.count(.screener)
        if let openID = ask.openID {
            let parts = openID.split(separator: "\u{1}", maxSplits: 1).map(String.init)
            if parts.count == 2 { answer.open = store.messages(thread: parts[1], account: parts[0], withTrash: ask.withTrash) }
        }
        return answer
    }

    /// Gives the views what was read. A list that did not change is left alone, so nothing is drawn again for it.
    private func apply(_ answer: ListAnswer) {
        if outbox != answer.outbox { outbox = answer.outbox }
        if threads != answer.threads { threads = answer.threads }
        if unfiltered != answer.unfiltered { unfiltered = answer.unfiltered }
        if unsubscribes != answer.unsubscribes { unsubscribes = answer.unsubscribes }
        if !selection.isEmpty { selection.formIntersection(Set(threads.map(\.id))) }
        if found != nil, found?.count != threads.count { found?.count = threads.count }
        if needsReply != answer.needsReply { needsReply = answer.needsReply }
        if followUps != answer.followUps { followUps = answer.followUps }
        if counts != answer.counts { counts = answer.counts }
        let inboxes = answer.counts[.inbox(nil)] ?? 0
        if unread != inboxes { unread = inboxes }
        if screenerCount != answer.screenerCount { screenerCount = answer.screenerCount }
        // The open conversation may have left this list (archived, or answered): the reader keeps showing it
        // until you move on.
        if openID != nil, let open = answer.open {
            if messages != open { messages = open }
            for mail in open where expanded.contains(mail.id) { loadBody(mail) }
        }
        MailNotices.settle()
    }

    func reload() {
        // What a quiet refresh is reading right now is older than this.
        reloadTurn += 1
        reloadTask?.cancel()
        reloadTask = nil
        reloadReading = false
        reloadAgain = false
        groupNewMail()
        if place != .search, found != nil { found = nil; findPlan = nil; closeIDs = [] }
        apply(Self.read(listAsk(), store: store, rows: place == .search ? searchRows() : nil))
    }

    private func searchChanged() {
        searchTask?.cancel()
        let text = searchText.trimmingCharacters(in: .whitespaces)
        if text.isEmpty {
            if place == .search { place = beforeSearch }
            return
        }
        if place != .search { beforeSearch = place }
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.place == .search { self.reload() } else { self.place = .search }
            // The typing has stopped for a moment: a model reads what the words ask for.
            try? await Task.sleep(nanoseconds: 520_000_000)
            guard !Task.isCancelled else { return }
            self.readWithModel()
        }
    }

    var openThread: MailThreadRow? { threads.first { $0.id == openID } }

    /// The list on screen holds mail of more than one account.
    var listSpansAccounts: Bool {
        guard accounts.count > 1 else { return false }
        if case .inbox(let id?) = place, account(id) != nil { return false }
        return Set(threads.map(\.latest.account)).count > 1 || place == .inbox(nil)
    }

    /// The list is cut up by account, as picked in the title's menu.
    var groupsByAccount: Bool { prefs.listGroup == "account" && listSpansAccounts && place != .sendLater && place != .followUps }

    /// Rows name their account when the list mixes accounts and its groups do not say it.
    var rowsNameAccount: Bool { listSpansAccounts && !groupsByAccount }

    /// Shows one mail's conversation, from wherever you are: a banner, the sidebar, a side panel.
    func show(_ id: Int64) {
        guard let row = store.message(id: id) else { return }
        app.browser.showMail()
        composer = nil
        if !searchText.isEmpty { searchText = "" }
        let home: MailPlace = row.role == "inbox" || row.role.isEmpty ? .inbox(nil) : .role(row.role)
        if place != home { place = home }
        openID = row.account + "\u{1}" + row.thread
    }

    /// The conversation after this one in the list, to move on to when this one is filed away.
    func neighbour(of id: String) -> String? {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return nil }
        if threads.indices.contains(index + 1) { return threads[index + 1].id }
        return index > 0 ? threads[index - 1].id : nil
    }

    func selectNext(_ offset: Int) {
        guard !threads.isEmpty else { return }
        let index = threads.firstIndex { $0.id == openID }.map { $0 + offset } ?? (offset > 0 ? 0 : threads.count - 1)
        if threads.indices.contains(index) { composer = nil; openID = threads[index].id }
    }

    // MARK: Reading

    private func loadOpen(keep: Bool = false) {
        guard let openID else { messages = []; expanded = []; return }
        let parts = openID.split(separator: "\u{1}", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let all = store.messages(thread: parts[1], account: parts[0], withTrash: place == .role("trash") || place == .role("junk"))
        messages = all
        MailPerf.mark("conversation read: \(all.count) mails")
        if !keep {
            // The newest mail opens, and every mail you have not read yet.
            expanded = Set(all.filter { !$0.seen }.map(\.id))
            if let last = all.last { expanded.insert(last.id) }
            let fresh = all.filter { !$0.seen && !$0.mine }
            if !fresh.isEmpty { setRead(true, mails: fresh) }
        }
        for mail in all where expanded.contains(mail.id) { loadBody(mail) }
    }

    func toggle(_ mail: MailRow) {
        if expanded.contains(mail.id) { expanded.remove(mail.id) } else { expanded.insert(mail.id); loadBody(mail) }
    }

    /// Shows a mail of the open conversation in full.
    func unfold(_ mail: MailRow) {
        guard !expanded.contains(mail.id) else { return }
        expanded.insert(mail.id)
        loadBody(mail)
    }

    /// Every mail of the open conversation in full, or only its newest.
    func unfoldAll(_ all: Bool) {
        if all {
            expanded = Set(messages.map(\.id))
            messages.forEach(loadBody)
        } else {
            expanded = Set(messages.last.map { [$0.id] } ?? [])
        }
    }

    /// Reads a mail's source into what the reader shows. Fetches it first when it is not on this Mac yet.
    /// The reading (opening the locked file, taking the mail apart, cleaning its page) is done away from the
    /// screen's work.
    func loadBody(_ mail: MailRow) {
        guard bodies[mail.id] == nil, !loading.contains(mail.id) else { return }
        loading.insert(mail.id)
        let store = store, own = ownAddresses
        let session = sessions[mail.account]
        let trusted = account(mail.account)?.trustedServers ?? []
        let open = !prefs.blockRemote || picturesOnce.contains(mail.id)
        // The mails before it in the conversation: a copy of one of them at the end of this mail is folded away.
        let before = messages.contains { $0.id == mail.id } ? messages.filter { $0.id != mail.id && $0.date <= mail.date } : []
        let read: @Sendable () -> MailBody? = {
            guard let raw = store.raw(id: mail.id) else { return nil }
            let row = store.message(id: mail.id) ?? mail
            let earlier = before.compactMap { one -> MailQuoted? in
                let words = store.words(of: one.id, limit: 600)
                return words.isEmpty ? nil : MailQuoted(text: words, from: one.from)
            }
            return MailBody.read(raw, mail: row, allowRemote: open || store.picturesAllowed(for: mail.from.address), own: own, trusted: trusted,
                                 knownDomains: store.knownDomains(), earlier: earlier)
        }
        MailPerf.mark("mail \(mail.id) asked for")
        // The reading starts now, while the window is still busy drawing the conversation.
        let first = Task.detached(priority: .userInitiated, operation: read)
        Task {
            var body = await first.value
            MailPerf.mark("mail \(mail.id) read from this Mac: \(body == nil ? "not here" : "here")")
            var problem: String?
            if body == nil {
                do { try await session?.body(for: mail.id) } catch { problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
                body = await Task.detached(priority: .userInitiated, operation: read).value
            }
            MailPerf.mark("body \(mail.id) ready")
            self.loading.remove(mail.id)
            self.bodies[mail.id] = body ?? MailBody.missing(problem ?? "This mail is not on this Mac yet. Kea will get it when you are online.")
        }
    }

    /// Shows the remote pictures of one mail, or of every mail from its sender from now on.
    func showPictures(_ mail: MailRow, always: Bool) {
        if always { store.setPicturesAllowed(true, for: mail.from.address) } else { picturesOnce.insert(mail.id) }
        bodies[mail.id] = nil
        loadBody(mail)
    }

    // MARK: Doing things to mail

    func mails(of thread: MailThreadRow) -> [MailRow] {
        store.messages(thread: thread.latest.thread, account: thread.latest.account, withTrash: true)
    }

    func push(_ account: String) {
        guard let session = sessions[account] else { return }
        Task { await session.flush() }
    }

    func setRead(_ read: Bool, mails: [MailRow]) {
        let changed = mails.filter { $0.seen != read }
        guard !changed.isEmpty else { return }
        store.setFlag("\\Seen", on: read, ids: changed.map(\.id))
        for mail in changed where !keepsFoldersHere(mail.account) {
            store.addPending(account: mail.account, mailbox: mail.mailbox, uid: mail.uid, kind: read ? "flag+" : "flag-", argument: "\\Seen")
        }
        for account in Set(changed.map(\.account)) { push(account) }
        reload()
    }

    func setRead(_ read: Bool, thread: MailThreadRow) {
        setRead(read, mails: mails(of: thread).filter { !$0.mine })
    }

    func toggleFlag(_ thread: MailThreadRow) {
        let on = !thread.flagged
        // The flag sits on the newest mail; taking it off clears every mail of the conversation.
        let all = mails(of: thread)
        let targets = on ? [thread.latest] : all.filter(\.flagged)
        store.setFlag("\\Flagged", on: on, ids: targets.map(\.id))
        for mail in targets where !keepsFoldersHere(mail.account) {
            store.addPending(account: mail.account, mailbox: mail.mailbox, uid: mail.uid, kind: on ? "flag+" : "flag-", argument: "\\Flagged")
        }
        push(thread.latest.account)
        reload()
    }

    /// The same for a conversation that is not in the list on screen: one named by a banner.
    private func file(account: String, thread key: String, to role: String, from roles: Set<String>, done: String?) {
        let id = account + "\u{1}" + key
        guard store.mailbox(account: account, role: role) ?? (role == "archive" ? store.mailbox(account: account, role: "all") : nil) != nil else {
            app.toast("\(self.account(account)?.name ?? "This account") has no \(role == "archive" ? "Archive" : role.capitalized) folder.")
            return
        }
        let next = neighbour(of: id)
        guard move(account: account, thread: key, to: role, from: roles) else { return }
        if !keepsFoldersHere(account) { push(account) }
        if openID == id { openID = next }
        reload()
        if let done { app.toast(done) }
    }

    /// Moves one conversation in the saved mail and notes it for the server. False when there was nothing to move.
    func move(account: String, thread key: String, to role: String, from roles: Set<String>) -> Bool {
        guard let target = store.mailbox(account: account, role: role) ?? (role == "archive" ? store.mailbox(account: account, role: "all") : nil) else { return false }
        let all = store.messages(thread: key, account: account, withTrash: true)
        let moving = all.flatMap { store.copies(of: $0) }.filter { roles.contains($0.role) && $0.mailbox != target.path }
        guard !moving.isEmpty else { return false }
        if keepsFoldersHere(account) {
            // The folders are on this Mac: the mail itself moves, and nothing is told to the server.
            store.moveLocal(ids: moving.map(\.id), to: target.path)
        } else {
            var seen = Set<Int64>()
            for mail in moving where seen.insert(mail.id).inserted {
                store.addPending(account: mail.account, mailbox: mail.mailbox, uid: mail.uid, kind: "move", argument: target.path)
            }
            store.removeNow(ids: Array(seen))
        }
        return true
    }

    /// Does one thing to every conversation of a list: a group's "Archive All" and "Delete All".
    /// Says how many moved. Nothing is asked here.
    @discardableResult
    func fileAll(in place: MailPlace, to role: String) -> Int {
        guard let query = query(for: place) else { return 0 }
        let rows = store.allThreads(query)
        let from: Set<String> = role == "archive" ? ["inbox"] : ["inbox", "archive", "all", "sent", "drafts", "junk", ""]
        var moved = 0
        var touched = Set<String>()
        for row in rows where move(account: row.latest.account, thread: row.latest.thread, to: role, from: from) {
            moved += 1
            touched.insert(row.latest.account)
        }
        for account in touched where !keepsFoldersHere(account) { push(account) }
        if let openID, rows.contains(where: { $0.id == openID }) { self.openID = nil }
        reload()
        return moved
    }

    /// Marks every mail of a list as read.
    @discardableResult
    func readAll(in place: MailPlace) -> Int {
        guard let query = query(for: place) else { return 0 }
        let unread = store.mails(query, unreadOnly: true).filter { !$0.mine }
        setRead(true, mails: unread)
        return unread.count
    }

    func archive(_ thread: MailThreadRow) {
        file([thread], to: "archive")
    }

    /// Archives the conversation one mail belongs to: from a banner, or from the card under the Mail button.
    func archive(mail row: MailRow, quietly: Bool) {
        file(account: row.account, thread: row.thread, to: "archive", from: ["inbox"], done: quietly ? nil : "Archived")
    }

    /// Moves one mail to Trash without a word: a sign-in code that was used has done its job.
    func trashQuietly(_ mail: MailRow) {
        guard mail.role == "inbox", let target = store.mailbox(account: mail.account, role: "trash") else { return }
        if openID == "\(mail.account)\u{1}\(mail.thread)", messages.count <= 1 { openID = nil }
        if keepsFoldersHere(mail.account) {
            store.moveLocal(ids: [mail.id], to: target.path)
        } else {
            store.addPending(account: mail.account, mailbox: mail.mailbox, uid: mail.uid, kind: "move", argument: target.path)
            store.removeNow(ids: [mail.id])
            push(mail.account)
        }
        reload()
    }

    func trash(_ thread: MailThreadRow) {
        if thread.latest.role == "trash" {
            // Already in Trash: this deletes it for good, so it is asked first.
            let alert = NSAlert()
            alert.messageText = "Delete this conversation for good?"
            let here = keepsFoldersHere(thread.latest.account)
            let alsoThere = account(thread.latest.account)?.popRemoveDeleted == true
            alert.informativeText = !here ? "It is removed from the server too. This cannot be undone."
                : (alsoThere ? "It is deleted from this Mac, and its copy on the server is removed too. This cannot be undone."
                             : "It is deleted from this Mac. This cannot be undone. A copy that is still on the server stays there.")
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let next = neighbour(of: thread.id)
            deleteForGood([thread])
            if openID == thread.id { openID = next }
            reload()
            return
        }
        file([thread], to: "trash")
    }

    /// Removes conversations that sit in Trash, here and (as the account is set up) on the server. Asks nothing.
    func deleteForGood(_ rows: [MailThreadRow]) {
        for thread in rows {
            let account = thread.latest.account
            let gone = mails(of: thread).filter { $0.role == "trash" }
            if keepsFoldersHere(account) {
                if self.account(account)?.popRemoveDeleted == true { store.popDoom(messages: gone.map(\.id)) }
            } else {
                for mail in gone { store.addPending(account: mail.account, mailbox: mail.mailbox, uid: mail.uid, kind: "delete") }
            }
            store.removeNow(ids: gone.map(\.id))
        }
        for account in Set(rows.map(\.latest.account)) { push(account) }
    }

    /// Puts an archived or trashed conversation back in the inbox.
    func moveToInbox(_ thread: MailThreadRow) {
        file([thread], to: "inbox")
    }

    func snooze(_ thread: MailThreadRow, until: Date?) {
        snooze([thread], until: until)
    }

    /// Yes or no to a sender who never wrote before.
    func screen(_ address: String, yes: Bool) {
        store.setVerdict(yes ? "yes" : "no", for: address)
        reload()
        app.toast(yes ? "Mail from \(address) stays in your inbox" : "Mail from \(address) is kept out of your inbox")
    }

    // MARK: Writing

    func compose(_ composer: MailComposer) {
        self.composer = composer
    }

    func newMessage(to: [MailPerson] = [], subject: String = "", text: String = "") {
        guard !accounts.isEmpty else { adding = MailAddModel(); return }
        let from: String
        if case .inbox(let id?) = place { from = id } else { from = openThread?.latest.account ?? accounts[0].id }
        composer = MailComposer(account: from, to: to, subject: subject, text: text)
    }

    /// Queues a mail to go out: after the Undo Send wait, or at a later time.
    func send(_ out: MailOutgoing, later: Bool, keepingComposer: Bool = false) {
        store.queue(out)
        // An answer typed into a banner leaves the mail you are writing in Kea alone.
        if !keepingComposer { composer = nil }
        if !later { undoable = out }
        reload()
        if later { app.toast("Will send " + MailFormat.when(out.sendAt)) }
    }

    /// Takes back a mail that has not gone yet and opens it for writing again.
    func undoSend() {
        guard let out = undoable ?? outbox.last else { return }
        cancelOutgoing(out, reopen: true)
    }

    func cancelOutgoing(_ out: MailOutgoing, reopen: Bool) {
        guard store.outbox().contains(where: { $0.id == out.id && $0.state != "sending" }) else { return }
        let remind = store.plannedFollowUp(id: out.id)
        store.removeOutgoing(id: out.id)
        store.removeFollowUp(id: out.id)
        if undoable?.id == out.id { undoable = nil }
        if out.id.hasPrefix("invite-") {
            // An answer to an invite is not a mail to edit: taking it back means you did not answer.
            store.removeInviteAnswer(out: out.id)
            inviteStamp += 1
        } else if reopen {
            let again = MailComposer(reopening: out)
            again.remindDays = remind
            composer = again
        }
        reload()
    }

    func sendNow(_ out: MailOutgoing) {
        var now = out
        now.sendAt = Date()
        now.state = "waiting"
        now.error = ""
        store.queue(now)
        reload()
    }

    /// Once a second: sends what is due, wakes snoozes, and lets the Undo Send count down.
    private func tick() {
        let now = Date()
        if let undoable, undoable.sendAt <= now { self.undoable = nil }
        let due = store.outbox().filter { $0.state == "waiting" && $0.sendAt <= now }
        for out in due {
            guard let session = sessions[out.account] else { continue }
            store.setOutgoing(id: out.id, state: "sending")
            Task {
                do {
                    try await session.send(out)
                    self.store.removeOutgoing(id: out.id)
                    // The days of a follow-up reminder count from when the mail really left.
                    self.store.startFollowUp(id: out.id)
                    if out.answering != 0 { self.store.setFlag("\\Answered", on: true, ids: [out.answering]) }
                } catch {
                    let why = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    self.store.setOutgoing(id: out.id, state: "failed", error: why)
                    self.app.toast("“\(out.subject)” was not sent: \(why)")
                }
                self.reload()
            }
        }
        if !due.isEmpty { reload() }
        let woke = store.wakeSnoozes(now: now)
        if !woke.isEmpty {
            reload()
            MailNotices.woke(woke.count)
        }
        extrasTick(now)
    }

    /// Seconds left to undo the mail that was just sent.
    var undoSecondsLeft: Int { max(0, Int((undoable?.sendAt.timeIntervalSinceNow ?? 0).rounded(.up))) }
}

/// Short dates and times for mail lists.
enum MailFormat {
    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
    private static let weekday: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE")
        return f
    }()
    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("d MMM")
        return f
    }()
    private static let dayYear: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("d MMM yyyy")
        return f
    }()

    /// The time alone, for a mail that stands under a line with its day.
    static func clock(_ date: Date) -> String { time.string(from: date) }

    /// For a list row: the time today, the weekday this week, else the date.
    static func short(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return time.string(from: date) }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day, days < 7, days > 0 {
            return weekday.string(from: date)
        }
        return calendar.component(.year, from: date) == calendar.component(.year, from: now) ? day.string(from: date) : dayYear.string(from: date)
    }

    /// For the reader and for toasts: "Today, 9:41 AM", "Thursday, 8:00 AM", "12 Jan, 7:25 AM".
    static func when(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Today, " + time.string(from: date) }
        if calendar.isDateInYesterday(date) { return "Yesterday, " + time.string(from: date) }
        if calendar.isDateInTomorrow(date) { return "Tomorrow, " + time.string(from: date) }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day, abs(days) < 7 {
            let f = DateFormatter()
            f.setLocalizedDateFormatFromTemplate("EEEE")
            return f.string(from: date) + ", " + time.string(from: date)
        }
        return short(date, now: now) + ", " + time.string(from: date)
    }

    /// The list's group for a date: "Today", "Yesterday", "This Week", "Earlier".
    static func group(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) || date > now { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day, days < 7 { return "This Week" }
        return "Earlier"
    }

    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// Two letters for the round badge beside a sender.
    static func initials(_ person: MailPerson) -> String {
        let words = person.shown.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(2)
        let letters = words.compactMap { $0.first }.map { String($0).uppercased() }.joined()
        return letters.isEmpty ? "?" : letters
    }
}
