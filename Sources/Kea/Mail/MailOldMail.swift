import Foundation
import Network
import KeaCore

/// What the fetch of old mail is doing.
enum MailOldState: Equatable {
    /// Nothing is left to do: all the mail of every account is here.
    case done
    case working
    /// Old mail is not wanted.
    case off
    case waitingForPower
    case diskNearlyFull
    /// A phone hotspot, or Low Data Mode.
    case costlyLine
    /// The day's share of the line is used up.
    case tomorrow
    /// A mail server could not be asked.
    case away
}

/// How much mail is on this Mac.
struct MailOldHeld: Equatable {
    var mails = 0
    var oldest: Date?
    /// Mails whose text is still to come.
    var noText = 0
}

/// Bringing in the mail from before an account was added.
///
/// A new account starts with the last two months of each folder. The rest comes in the background, the newest
/// first: the lists of every folder, then the text. It is a great deal of mail, so it only moves while the Mac
/// is on power, on a line that costs nothing extra, with room on the disk, and a share a day for each account.
extension MailModel {
    /// How many mails one step lists, or fetches the text of.
    static let oldStep = 50
    /// The fetch stops while less than this is free on the disk.
    static let oldDiskFloor: Int64 = 10 << 30
    /// The most old mail text taken from one account in a day. Mail providers cut an app off that takes much
    /// more (Gmail at 2.5 GB a day), and then no new mail comes either.
    static let oldDayShare = 1 << 30

    /// Why old mail does not move right now, or nil when it may.
    var oldHold: MailOldState? {
        #if DEBUG
        if let pretend = DebugState.oldHold { return pretend }
        #endif
        if Self.onBattery || ProcessInfo.processInfo.isLowPowerModeEnabled { return .waitingForPower }
        if MailLine.costly { return .costlyLine }
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        if let free, free < Self.oldDiskFloor { return .diskNearlyFull }
        return nil
    }

    /// Goes on with the walk through old mail, if it is not under way. Cheap to call: with nothing to do it
    /// asks no server.
    func oldSoon() {
        guard oldFetching == nil, store.isOpen, !accounts.isEmpty else { return }
        oldRetry?.cancel()
        oldRetry = nil
        oldFetching = Task { [weak self] in
            var finished: Set<String> = []
            var failed = false
            var steps = 0
            while !Task.isCancelled, let self {
                if let hold = self.oldHold {
                    self.oldEnded(hold)
                    return
                }
                let take = self.prefs.keepsOldMail
                var worked = false
                for id in self.accounts.map(\.id) where !finished.contains(id) {
                    guard let session = self.session(id) else { continue }
                    let step = await session.walkOld(count: Self.oldStep, take: take, texts: self.oldSpent(id) < Self.oldDayShare)
                    guard !Task.isCancelled else { return }
                    if step.bytes > 0 { self.oldSpend(id, step.bytes) }
                    if !step.inbox.isEmpty { self.groupOld(step.inbox) }
                    if step.failed {
                        // This server is left alone for now. One more try comes in a while.
                        finished.insert(id)
                        failed = true
                    } else if step.more {
                        worked = true
                    } else {
                        finished.insert(id)
                    }
                }
                guard worked else { break }
                if self.oldState != .working { self.oldState = .working }
                steps += 1
                if steps % 10 == 1 { self.oldCount() }
                // A breath between steps: the server and the Mac have other work.
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            guard !Task.isCancelled, let self else { return }
            let take = self.prefs.keepsOldMail
            self.oldCount()
            let spent = self.accounts.contains { self.oldSpent($0.id) >= Self.oldDayShare }
            self.oldEnded(failed ? .away : !take ? .off : spent ? .tomorrow : .done)
            if failed {
                self.oldRetry = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 120_000_000_000)
                    guard !Task.isCancelled else { return }
                    self?.oldRetry = nil
                    self?.oldSoon()
                }
            }
        }
    }

    /// Old inbox mail that came in, or got its text, joins the groups it fits. (New mail is looked at on every
    /// refresh of the lists, the newest few hundred: old mail would never be among them.)
    private func groupOld(_ ids: [Int64]) {
        let groups = prefs.groups.filter { !$0.rule.any.isEmpty }
        if !groups.isEmpty {
            let rows = ids.compactMap { store.message(id: $0) }
            for group in groups { store.addGroupMail(group.id, ids: rows.filter { group.rule.matches($0) }.map(\.id)) }
        }
        // A model has more to read: what it is, and whether it fits a group with a question.
        sortSoon()
        judgeSoon()
    }

    private func oldEnded(_ state: MailOldState) {
        oldFetching = nil
        if oldState != state { oldState = state }
    }

    /// The switch in Settings was turned.
    func oldSwitched() {
        oldCount()
        if !prefs.keepsOldMail, oldFetching == nil { oldState = .off }
        oldSoon()
    }

    /// Counts the mail that is here, for the line in Settings. Away from the screen's work: it is a great deal of mail.
    func oldCount() {
        let store = store
        Task.detached(priority: .utility) {
            let held = store.held(smallerThan: MailSession.biggestUnasked)
            let next = MailOldHeld(mails: held.mails, oldest: held.oldest, noText: held.noText)
            await MainActor.run {
                let mail = MailModel.shared
                if next != mail.oldHeld { mail.oldHeld = next }
            }
        }
    }

    /// Old mail came in, or its text did. Nobody waits for it, and there is a great deal of it: the lists are
    /// read again once in a while, not for every step.
    func oldCame() {
        guard oldReload == nil else { return }
        oldReload = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.oldReload = nil
            MailTies.shared.changed()
            MailIndexing.shared.kick()
            self.reloadSoon()
        }
    }

    // MARK: A share a day

    private var oldSpentFile: URL { folder.appendingPathComponent("old-mail-day.json") }

    private static func today() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    /// How many bytes of old mail text came from an account today.
    func oldSpent(_ account: String) -> Int {
        guard let data = try? Data(contentsOf: oldSpentFile), let saved = try? JSONDecoder().decode(MailOldDay.self, from: data),
              saved.day == Self.today() else { return 0 }
        return saved.bytes[account] ?? 0
    }

    private func oldSpend(_ account: String, _ bytes: Int) {
        var saved = (try? Data(contentsOf: oldSpentFile)).flatMap { try? JSONDecoder().decode(MailOldDay.self, from: $0) } ?? MailOldDay()
        if saved.day != Self.today() { saved = MailOldDay(day: Self.today()) }
        saved.bytes[account, default: 0] += bytes
        if let data = try? JSONEncoder().encode(saved) { try? data.write(to: oldSpentFile, options: .atomic) }
    }

    // MARK: Words

    /// What Settings says under the switch.
    var oldLine: String {
        let held = oldHeld
        let month = DateFormatter()
        month.dateFormat = "MMMM yyyy"
        let here = held.mails == 0 ? "" : "\(held.mails.formatted()) mails are here" + (held.oldest.map { ", back to \(month.string(from: $0))." } ?? ".")
        let toCome = held.noText > 0 ? " The text of \(held.noText.formatted()) is still to come." : ""
        // The day's share is used up, and it was enough: nothing waits.
        switch oldState == .tomorrow && held.noText == 0 ? .done : oldState {
        case .off: return "Off. Kea fetches the last two months of each folder, and what comes after. Old mail that is here already stays."
        case .working: return "Fetching, the newest first. " + here + toCome
        case .done:
            return held.mails == 0 ? "The mail from before you added an account comes in too, in the background."
                : "All your mail is here: \(held.mails.formatted()) mails" + (held.oldest.map { ", back to \(month.string(from: $0))." } ?? ".")
                + (held.noText > 0 ? " The server did not hand over the text of \(held.noText.formatted())." : "")
        case .waitingForPower: return "On hold until the Mac is on power. " + here + toCome
        case .diskNearlyFull: return "On hold: less than 10 GB is free on this Mac’s disk. " + here + toCome
        case .costlyLine: return "On hold while the Mac is on a phone hotspot or in Low Data Mode. " + here + toCome
        case .tomorrow: return "Today’s share is fetched (1 GB an account, so your mail provider does not cut Kea off). More comes tomorrow. " + here + toCome
        case .away: return "A mail server did not answer. Kea tries again in a moment. " + here + toCome
        }
    }
}

/// How much old mail text came today, by account.
private struct MailOldDay: Codable {
    var day = ""
    var bytes: [String: Int] = [:]
}

/// Whether the line to the net costs extra right now.
private enum MailLine {
    static let monitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.start(queue: .global(qos: .utility))
        return monitor
    }()

    /// A phone hotspot, or Low Data Mode.
    static var costly: Bool {
        let path = monitor.currentPath
        return path.isExpensive || path.isConstrained
    }
}
