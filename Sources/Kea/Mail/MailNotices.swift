import AppKit
import KeaCore
import UserNotifications

/// What is on show about new mail, for the views: the card under the Mail button, the rows lit in the list,
/// and the mail the Dock's letter stands for.
@MainActor
@Observable
final class MailNoticeBoard {
    static let shared = MailNoticeBoard()
    /// The card under the Mail button names these, newest first. Empty: no card.
    var card: [MailRow] = []
    /// The pointer is over the card: it stays.
    var held = false { didSet { if !held, oldValue { MailNotices.leaveSoon(after: 1.5) } } }
    /// Mail that slid into the list you are reading a moment ago.
    var lit: Set<Int64> = []
    /// New mail you have not looked at yet. The letter in the Dock counts these.
    var fresh: [Int64] = []
}

/// New mail, told quietly. Behind: the bird in the Dock picks up a letter, and people you write to (and sign-in
/// codes) get one banner for all that lands together. In front: a small card under the Mail button, and no banner.
/// Newsletters and receipts only move the number on the Mail button.
@MainActor
enum MailNotices {
    /// How loud a new mail is.
    enum Weight { case banner, waits, silent }

    static let sounds = ["Glass", "Ping", "Pop", "Purr", "Tink"]
    /// Mails that land this close together share one banner.
    static let together: TimeInterval = 20
    static let cardStays: TimeInterval = 5

    private static var asked = false
    private static var setUp = false
    private static var burst: (start: Date, id: String, rows: [MailRow])?
    private static var leaving: Task<Void, Never>?
    private static var board: MailNoticeBoard { .shared }
    private static var mail: MailModel { .shared }

    private static var testing: Bool { ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1" }

    /// macOS asks once whether Kea may show notifications. Asked when the first account is added, not before.
    static func askMac() {
        guard !asked, !testing else { return }
        asked = true
        WebNotifications.shared.takeClicks()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        register()
    }

    /// What a banner offers: clear one mail or answer it without opening Kea, or clear a handful at once.
    private static func register() {
        let read = UNNotificationAction(identifier: "kea.mail.read", title: "Mark as Read", options: [])
        let archive = UNNotificationAction(identifier: "kea.mail.archive", title: "Archive", options: [])
        let reply = UNTextInputNotificationAction(identifier: "kea.mail.reply", title: "Reply", options: [],
                                                  textInputButtonTitle: "Send", textInputPlaceholder: "Your answer")
        let open = UNNotificationAction(identifier: "kea.mail.open", title: "Open Mail", options: [.foreground])
        UNUserNotificationCenter.current().getNotificationCategories { old in
            let mine = [UNNotificationCategory(identifier: "kea.mail.one", actions: [reply, read, archive], intentIdentifiers: []),
                        UNNotificationCategory(identifier: "kea.mail.many", actions: [read, open], intentIdentifiers: [])]
            UNUserNotificationCenter.current().setNotificationCategories(old.filter { !$0.identifier.hasPrefix("kea.mail.") }.union(mine))
        }
    }

    /// Kea coming to the front with the inbox on screen counts as having looked.
    static func start() {
        guard !setUp else { return }
        setUp = true
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { lookedIfWatching() }
        }
        if !testing {
            WebNotifications.shared.takeClicks()
            register()
        }
    }

    // MARK: What a mail gets

    static func weight(of row: MailRow) -> Weight {
        let prefs = mail.prefs
        guard !row.mine, !row.seen, row.role == "inbox" || row.role.isEmpty else { return .silent }
        guard prefs.tellAbout != "nothing", mail.account(row.account)?.quiet != true else { return .silent }
        // A sender you told to stay out stays out.
        guard mail.store.verdict(for: row.from.address) != "no" else { return .silent }
        // A rule you wrote goes before everything Kea would pick by itself.
        if mail.ruleQuiet.contains(row.id) { return .silent }
        if mail.ruleLoud.contains(row.id) { return .banner }
        // A group, or a sort of mail, that you told to always speak up or to keep still.
        switch mail.noticeWish(for: row) {
        case "never": return .silent
        case "always": return .banner
        default: break
        }
        if prefs.tellAbout == "all" { return .banner }
        if !row.code.isEmpty { return .banner }
        guard row.kind == "person" else { return .silent }
        return mail.store.haveWritten(to: row.from.address) ? .banner : .waits
    }

    /// Kea is the app in front.
    static var inFront: Bool {
        #if DEBUG
        if let forced = DebugState.mailFront { return forced }
        #endif
        return NSApp.isActive
    }

    /// The inbox list is what you are looking at right now.
    static var watching: Bool {
        guard inFront, AppModel.shared.browser.inMail, mail.composer == nil, mail.adding == nil else { return false }
        if case .inbox = mail.place { return true }
        return false
    }

    /// Mail that just came into an inbox.
    static func arrived(_ ids: [Int64], account: String) {
        start()
        let rows = ids.compactMap { mail.store.message(id: $0) }
        let loud = rows.filter { weight(of: $0) == .banner }
        let waits = rows.filter { weight(of: $0) == .waits }
        // Reading that very list: the new rows slide in and are lit for a moment. That is notice enough.
        if watching {
            light(rows.filter { !$0.mine }.map(\.id))
            return
        }
        guard !loud.isEmpty || !waits.isEmpty else { return }
        let prefs = mail.prefs
        let front = inFront
        if prefs.whenBehind != "nothing" {
            board.fresh.append(contentsOf: (loud + waits).map(\.id).filter { !board.fresh.contains($0) })
            MailDock.show(board.fresh.count)
        }
        if front {
            guard !loud.isEmpty else { return }
            // A video filling the screen is left alone: only the number moves.
            if prefs.whenFront == "card", !videoFillsScreen { drop(loud) }
            if prefs.soundInFront { play(prefs.sound) }
        } else if prefs.whenBehind == "banner" {
            if !loud.isEmpty { banner(loud) }
            // Other people wait in Notification Center, with no banner and no sound.
            if !waits.isEmpty { quietNote(waits) }
        }
    }

    private static var videoFillsScreen: Bool {
        let browser = AppModel.shared.browser
        return !browser.inMail && browser.tab?.webView.fullscreenState == .inFullscreen
    }

    // MARK: In front

    private static func drop(_ rows: [MailRow]) {
        let known = Set(board.card.map(\.id))
        board.card = (rows.filter { !known.contains($0.id) }.sorted { $0.date > $1.date } + board.card).prefix(40).map { $0 }
        #if DEBUG
        DebugState.mailNotes.append("card | " + board.card.map { $0.from.shown + ": " + $0.subject }.joined(separator: " ; "))
        #endif
        leaveSoon(after: cardStays)
    }

    static func leaveSoon(after seconds: TimeInterval) {
        leaving?.cancel()
        leaving = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            // The pointer over the card holds it.
            if board.held { return }
            #if DEBUG
            if DebugState.mailCardStays { return }
            #endif
            board.card = []
        }
    }

    static func closeCard() {
        leaving?.cancel()
        board.card = []
    }

    private static func light(_ ids: [Int64]) {
        guard !ids.isEmpty else { return }
        board.lit.formUnion(ids)
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            board.lit.subtract(ids)
        }
    }

    // MARK: Behind

    /// One banner for mail that lands together. The first mail shows at once; what follows within the
    /// next seconds is folded into the same banner, without a second sound.
    private static func banner(_ rows: [MailRow]) {
        let now = Date()
        let first: Bool
        if let open = burst, now.timeIntervalSince(open.start) < together {
            burst = (open.start, open.id, open.rows + rows.filter { new in !open.rows.contains { $0.id == new.id } })
            first = false
        } else {
            burst = (now, "mail-\(Int(now.timeIntervalSince1970 * 10))", rows)
            first = true
        }
        guard let burst else { return }
        post(id: burst.id, rows: burst.rows, sound: first, passive: !first)
    }

    private static func quietNote(_ rows: [MailRow]) {
        if rows.count > 3 {
            post(id: "mail-quiet-\(rows[0].id)", rows: rows, sound: false, passive: true)
        } else {
            for row in rows { post(id: "mail-quiet-\(row.id)", rows: [row], sound: false, passive: true) }
        }
    }

    /// The words of a notice: one mail in full, or who wrote and how many.
    static func words(for rows: [MailRow]) -> (title: String, subtitle: String, body: String) {
        let accounts = Set(rows.map(\.account))
        let place = mail.accounts.count > 1 && accounts.count == 1 ? (mail.account(rows[0].account)?.name ?? "") : ""
        if rows.count == 1, let row = rows.first {
            return (row.from.shown, row.subject.isEmpty ? "(no subject)" : row.subject, row.snippet.isEmpty ? place : row.snippet)
        }
        var names: [String] = []
        for row in rows where !names.contains(row.from.shown) { names.append(row.from.shown) }
        let shown = names.prefix(2).joined(separator: names.count == 2 ? " and " : ", ")
        let who = names.count > 2 ? "\(shown) and \(names.count - 2) more" : shown
        return (who, "", "\(rows.count) new mails" + (place.isEmpty ? "" : " in \(place)"))
    }

    private static func post(id: String, rows: [MailRow], sound: Bool, passive: Bool) {
        let words = words(for: rows)
        #if DEBUG
        DebugState.mailNotes.append("\(passive ? "quiet" : "banner") | \(words.title) | \(words.subtitle) | \(words.body)")
        #endif
        guard !testing else { return }
        askMac()
        let content = UNMutableNotificationContent()
        content.title = String(words.title.prefix(120))
        content.subtitle = String(words.subtitle.prefix(160))
        content.body = String(words.body.prefix(300))
        content.threadIdentifier = "kea.mail"
        content.categoryIdentifier = rows.count == 1 ? "kea.mail.one" : "kea.mail.many"
        // No sound unless you picked one. A notice that only waits in Notification Center never has one.
        content.sound = sound ? bannerSound(mail.prefs.sound) : nil
        content.interruptionLevel = passive ? .passive : .active
        content.userInfo = ["mail": NSNumber(value: rows[0].id), "mails": rows.map { NSNumber(value: $0.id) }]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// Mail you sent that nobody answered in the time you set.
    static func noAnswer(_ due: [MailFollowUp]) {
        guard let first = due.first, mail.prefs.tellAbout != "nothing" else { return }
        let who = first.people.first ?? "them"
        let title = due.count == 1 ? "No answer yet from \(who)" : "\(due.count) mails have no answer yet"
        let body = due.count == 1 ? (first.subject.isEmpty ? "(no subject)" : first.subject) : "They are under Follow-ups in Mail."
        #if DEBUG
        DebugState.mailNotes.append("followup | \(title) | \(body)")
        #endif
        if inFront { AppModel.shared.toast(due.count == 1 ? title + ": " + body : title) }
        guard !testing, !inFront else { return }
        askMac()
        let content = UNMutableNotificationContent()
        content.title = String(title.prefix(120))
        content.body = String(body.prefix(300))
        content.threadIdentifier = "kea.mail"
        content.interruptionLevel = .passive
        content.userInfo = ["mail": NSNumber(value: 0)]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "mail-followup-\(Int(Date().timeIntervalSince1970))", content: content, trigger: nil))
    }

    /// Snoozed conversations came back.
    static func woke(_ count: Int) {
        guard mail.prefs.tellAbout != "nothing" else { return }
        #if DEBUG
        DebugState.mailNotes.append("woke | \(count)")
        #endif
        guard !testing else { return }
        askMac()
        let content = UNMutableNotificationContent()
        content.title = count == 1 ? "A snoozed conversation is back" : "\(count) snoozed conversations are back"
        content.body = "They are at the top of your inbox."
        content.threadIdentifier = "kea.mail"
        content.userInfo = ["mail": NSNumber(value: 0)]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "mail-woke-\(Int(Date().timeIntervalSince1970))", content: content, trigger: nil))
    }

    // MARK: Sound

    /// Plays one of the Mac's own sounds now: when you pick it in Settings, and for mail while Kea is in front.
    static func play(_ name: String) {
        guard sounds.contains(name), !testing else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    /// The sound a banner carries. The Mac plays it, so Focus and the Mac's own notification settings decide.
    /// The Mac only looks for a banner's sound in the user's own Library/Sounds, so the one you picked gets a
    /// copy there under Kea's name. Picking None takes the copy away again.
    private static func bannerSound(_ name: String) -> UNNotificationSound? {
        guard sounds.contains(name) else { return nil }
        let file = "Kea Mail \(name).aiff"
        return UNNotificationSound(named: UNNotificationSoundName(installSound(name) ? file : "\(name).aiff"))
    }

    private static var soundFolder: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Sounds", isDirectory: true)
    }

    /// Keeps the copy of the picked sound, and only that one.
    @discardableResult
    static func installSound(_ name: String) -> Bool {
        guard !testing else { return false }
        let files = FileManager.default
        let wanted = sounds.contains(name) ? "Kea Mail \(name).aiff" : ""
        for old in (try? files.contentsOfDirectory(atPath: soundFolder.path)) ?? [] where old.hasPrefix("Kea Mail ") && old.hasSuffix(".aiff") && old != wanted {
            try? files.removeItem(at: soundFolder.appendingPathComponent(old))
        }
        guard !wanted.isEmpty else { return false }
        let target = soundFolder.appendingPathComponent(wanted)
        if files.fileExists(atPath: target.path) { return true }
        let source = URL(fileURLWithPath: "/System/Library/Sounds/\(name).aiff")
        guard files.fileExists(atPath: source.path) else { return false }
        try? files.createDirectory(at: soundFolder, withIntermediateDirectories: true)
        return (try? files.copyItem(at: source, to: target)) != nil
    }

    // MARK: Having looked

    /// The inbox is on screen and Kea is in front: the letter in the Dock is gone, and so are the banners.
    static func lookedIfWatching() {
        guard watching else { return }
        closeCard()
        guard !board.fresh.isEmpty || MailDock.count > 0 else { return }
        board.fresh = []
        MailDock.show(0)
        clearBanners()
    }

    /// After the lists changed: mail that was read or filed elsewhere no longer counts as new.
    static func settle() {
        if watching { lookedIfWatching(); return }
        guard !board.fresh.isEmpty else { return }
        let still = board.fresh.filter { id in
            guard let row = mail.store.message(id: id) else { return false }
            return !row.seen && (row.role == "inbox" || row.role.isEmpty)
        }
        if still.count != board.fresh.count {
            board.fresh = still
            MailDock.show(still.count)
        }
        let gone = Set(board.card.map(\.id)).subtracting(board.card.filter { mail.store.message(id: $0.id).map { !$0.seen && $0.role == "inbox" } ?? false }.map(\.id))
        if !gone.isEmpty { board.card.removeAll { gone.contains($0.id) } }
    }

    private static func clearBanners() {
        guard !testing else { return }
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { shown in
            let mine = shown.filter { $0.request.content.userInfo["mail"] != nil }.map(\.request.identifier)
            if !mine.isEmpty { center.removeDeliveredNotifications(withIdentifiers: mine) }
        }
    }

    // MARK: Answers

    /// A banner, or one of its buttons, was clicked.
    static func answered(_ action: String, ids: [Int64], typed: String) {
        let rows = ids.compactMap { mail.store.message(id: $0) }
        switch action {
        case "kea.mail.read":
            mail.setRead(true, mails: rows)
        case "kea.mail.archive":
            for row in rows { mail.archive(mail: row, quietly: true) }
        case "kea.mail.reply":
            let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let row = rows.first else { return }
            // Nothing typed: the answer is written in Kea.
            if words.isEmpty { clicked(row.id); MailActions.reply(all: false, to: row) } else { MailActions.sendReply(to: row, text: words, keepingComposer: true) }
        default:
            clicked(ids.count == 1 ? (ids.first ?? 0) : 0)
        }
    }

    /// Kea comes forward with that conversation open, or with the inbox for a handful.
    static func clicked(_ id: Int64) {
        NSApp.activate()
        AppModel.shared.browser.window?.makeKeyAndOrderFront(nil)
        closeCard()
        if id != 0, mail.store.message(id: id) != nil { mail.show(id) } else {
            AppModel.shared.browser.showMail()
            if mail.place != .inbox(nil) { mail.place = .inbox(nil) }
        }
    }
}

/// The letter the bird in the Dock picks up while there is new mail you have not looked at.
@MainActor
enum MailDock {
    private(set) static var count = 0
    private static var plain: NSImage?

    static func show(_ new: Int) {
        guard new != count else { return }
        count = new
        // Without a letter the Dock shows Kea's own icon again.
        NSApp.applicationIconImage = new > 0 ? icon(count: new) : nil
    }

    /// Kea's icon with a letter at its lower right, and how many are new written on the letter.
    static func icon(count: Int) -> NSImage {
        let base = plain ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        plain = base
        let side: CGFloat = 512
        let image = NSImage(size: NSSize(width: side, height: side))
        image.lockFocusFlipped(false)
        defer { image.unlockFocus() }
        base.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .sourceOver, fraction: 1)
        guard let context = NSGraphicsContext.current?.cgContext else { return image }

        // The letter: a white envelope, a little tilted, as if held.
        let letter = CGRect(x: side * 0.47, y: side * 0.07, width: side * 0.46, height: side * 0.32)
        context.saveGState()
        context.translateBy(x: letter.midX, y: letter.midY)
        context.rotate(by: -7 * .pi / 180)
        context.translateBy(x: -letter.midX, y: -letter.midY)
        context.setShadow(offset: CGSize(width: 0, height: -side * 0.012), blur: side * 0.035, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        let paper = CGPath(roundedRect: letter, cornerWidth: side * 0.045, cornerHeight: side * 0.045, transform: nil)
        context.addPath(paper)
        context.setFillColor(NSColor(calibratedWhite: 0.99, alpha: 1).cgColor)
        context.fillPath()
        context.setShadow(offset: .zero, blur: 0, color: nil)
        // The flap.
        context.addPath(paper)
        context.clip()
        context.move(to: CGPoint(x: letter.minX, y: letter.maxY - side * 0.012))
        context.addLine(to: CGPoint(x: letter.midX, y: letter.midY - side * 0.02))
        context.addLine(to: CGPoint(x: letter.maxX, y: letter.maxY - side * 0.012))
        context.setStrokeColor(NSColor(calibratedWhite: 0.78, alpha: 1).cgColor)
        context.setLineWidth(side * 0.014)
        context.setLineJoin(.round)
        context.strokePath()
        // How many, on the letter.
        let text = count > 99 ? "99+" : "\(count)"
        let size = side * (text.count > 2 ? 0.15 : 0.2)
        let words = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .bold),
            .foregroundColor: NSColor(calibratedWhite: 0.13, alpha: 1),
        ])
        let box = words.size()
        // A patch of paper behind the number, so the flap's line does not cut through it.
        let patch = CGRect(x: letter.midX - box.width / 2 - side * 0.02, y: letter.minY + side * 0.02, width: box.width + side * 0.04, height: box.height * 0.8)
        context.setFillColor(NSColor(calibratedWhite: 0.99, alpha: 1).cgColor)
        context.fill(patch)
        words.draw(at: CGPoint(x: letter.midX - box.width / 2, y: letter.minY + side * 0.012))
        context.restoreGState()
        return image
    }
}
