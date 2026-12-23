import AppKit
import IOKit.ps
import KeaCore
import SwiftUI

/// A model reads each mail and sorts it: what it is, whether someone waits for your answer, and why. The fast
/// rules only make the first guess, so no list is empty while the model reads. You can sort mail by hand, once
/// or always for a sender, and the model takes that as your taste.
extension MailModel {
    /// How far back mail is read.
    static let sortDays = 30.0
    /// How far back a model on this Mac reads while the Mac runs on its battery. The rest waits for the power cable.
    static let batteryDays = 3.0
    /// After the model failed again and again, the reader rests this long before it tries once more.
    static let sortRest = 300.0
    /// The same for mail you sent: as far back as "Waiting on Others" looks.
    static let sentDays = 45.0

    enum SortOutcome { case moved, same, skipped, nobody, failed }

    /// Who may read mail of this account to sort it. A model outside this Mac only where the account says so in
    /// so many words: its first switch promises "only when you ask", and nobody asks for this.
    func sorter(for accountID: String, length: Int = 0) -> AIPick? {
        guard prefs.smartOnMac else { return nil }
        let outside = account(accountID).map { $0.claude && $0.sortOutside } ?? false
        guard let pick = AIHub.shared.pick(job: .sort, length: length, outsideAllowed: outside, preferOutside: outside) else { return nil }
        return pick.outside && !outside ? nil : pick
    }

    /// A model on this Mac is heavy: it waits while the Mac saves power or runs hot. One outside is not.
    private static var macIsBusy: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
    }

    private static var onBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (source as String) == kIOPMBatteryPowerKey
    }

    /// The mail waiting for a model, newest first. A model on this Mac reads less far back on battery.
    private func waiting(_ accounts: [String], limit: Int) -> (batch: [MailRow], count: Int) {
        let far = accounts.filter { sorter(for: $0)?.outside == true }
        let near = accounts.filter { !far.contains($0) }
        let full = Date().addingTimeInterval(-Self.sortDays * 86400)
        let short = Self.onBattery ? Date().addingTimeInterval(-Self.batteryDays * 86400) : full
        let version = MailSortCheck.version
        // What shows in Needs Reply by an old guess is read first, on battery too: it is little mail, and it is
        // the list you act on.
        let shown = store.toRead(since: full, version: version, accounts: accounts, limit: limit, shownOnly: true)
        let rest = (store.toRead(since: full, version: version, accounts: far, limit: limit) + store.toRead(since: short, version: version, accounts: near, limit: limit))
            .sorted { $0.date > $1.date }
        var seen = Set(shown.map(\.id))
        let batch = shown + rest.filter { seen.insert($0.id).inserted }
        let count = store.toReadCount(since: full, version: version, accounts: far) + store.toReadCount(since: short, version: version, accounts: near)
        return (Array(batch.prefix(limit)), max(count, shown.count))
    }

    private func readable(without away: Set<String> = []) -> [String] {
        accounts.map(\.id).filter { !away.contains($0) && sorter(for: $0) != nil }
    }

    /// Reads the mail no model has read yet, newest first, one at a time, in the background. Each mail is read
    /// once and what the model said is saved with it. Then the mail you sent gets its turn.
    func sortSoon() {
        guard sorting == nil, prefs.smartOnMac, Date() >= sortRestUntil, !readable().isEmpty else { return }
        sorting = Task { [weak self] in
            defer {
                self?.sorting = nil
                self?.sortLeft = 0
            }
            var failed = 0
            var skipped: Set<Int64> = []
            var away: Set<String> = []
            // Needs no model, so it comes first: mail you sent that no person will answer.
            self?.settleSentToMachines()
            while !Task.isCancelled, let self {
                let accounts = self.readable(without: away)
                guard !accounts.isEmpty, self.prefs.smartOnMac else { return }
                let found = self.waiting(accounts, limit: 12 + skipped.count)
                let batch = found.batch.filter { !skipped.contains($0.id) && !self.sortReading.contains($0.id) }
                guard !batch.isEmpty else { break }
                self.sortLeft = max(batch.count, found.count - skipped.count)
                var moved = false
                for mail in batch where !away.contains(mail.account) {
                    guard !Task.isCancelled, self.prefs.smartOnMac else { return }
                    switch await self.sortRead(mail) {
                    case .moved: moved = true; failed = 0
                    case .same: failed = 0
                    case .skipped: skipped.insert(mail.id)
                    case .nobody: away.insert(mail.account)
                    case .failed:
                        // A mail the model will not read keeps the rules' guess for now. When it refuses again and
                        // again it is busy or off: the rest waits for the next new mail.
                        failed += 1
                        skipped.insert(mail.id)
                        if failed >= 3 {
                            self.sortRestUntil = Date().addingTimeInterval(Self.sortRest)
                            if moved { self.reloadSoon() }
                            return
                        }
                    }
                    self.sortLeft = max(0, self.sortLeft - 1)
                    // A breath between mails: a model on this Mac is heavy, and the Mac has other work.
                    let far = self.sorter(for: mail.account)?.outside == true
                    try? await Task.sleep(nanoseconds: far ? 120_000_000 : 700_000_000)
                }
                if moved { self.reloadSoon() }
            }
            await self?.readSent(away: away)
        }
    }

    /// A model reads one inbox mail, and what it says is saved with the mail.
    func sortRead(_ mail: MailRow) async -> SortOutcome {
        guard !sortReading.contains(mail.id), let raw = store.raw(id: mail.id) else { return .skipped }
        // What the rules say, from the mail itself: the saved words may be an older reading's.
        let (rules, machine, rulesAsk) = MailDigest.sortFacts(raw, row: mail, own: ownAddresses)
        // Sign-in mail is the rules' call alone, and no model reads it: its code is for you only.
        if rules.kind == .code || mail.kind == "code" {
            store.markRead([mail.id], version: MailSortCheck.version)
            return .same
        }
        let text = MailSmart.words(of: mail, limit: 1400)
        guard let pick = sorter(for: mail.account, length: text.count + 1000), pick.outside || !Self.macIsBusy else { return .nobody }
        sortReading.insert(mail.id)
        defer { sortReading.remove(mail.id) }
        let listMail = MailDigest.isListMail(mail)
        let own = ownAddresses
        // What goes to a model outside this Mac is made only from mail of accounts that let it sort.
        let open = accounts.filter { $0.claude && $0.sortOutside }.map(\.id)
        let allOpen = open.count == accounts.count
        let asked = MailSortCheck.Asked(
            from: mail.from, subject: mail.subject,
            toReader: mail.to.contains { own.contains($0.address.lowercased()) },
            listMail: listMail,
            answers: !mail.inReplyTo.isEmpty || !mail.references.isEmpty,
            readerWrote: store.messages(thread: mail.thread, account: mail.account).contains { $0.mine && $0.date < mail.date },
            known: pick.outside && !allOpen ? nil : store.haveWritten(to: mail.from.address),
            machine: machine,
            earlier: store.handCounts(from: mail.from.address, accounts: pick.outside ? open : nil).compactMap { one in MailKind(rawValue: one.kind).map { ($0, one.count) } },
            examples: examples(for: mail, outside: pick.outside, small: pick.isApple),
            text: text)
        do {
            #if DEBUG
            DebugState.mailSortPrompt = MailSortCheck.prompt(asked)
            #endif
            var told = MailSortCheck.rules
            #if DEBUG
            if let tried = DebugState.mailSortRules { told = tried }
            #endif
            // Apple's model is handed the shape of the answer. Every other model writes it out.
            let answer = pick.isApple
                ? try await AppModel.shared.onDevice.sortMail(MailSortCheck.prompt(asked), instructions: told + MailSmart.guardLine)
                : try await AIHub.shared.run(pick, system: told + "\n\n" + MailSortCheck.shape + MailSmart.guardLine, prompt: MailSortCheck.prompt(asked))
            let reading = MailSortCheck.reading(in: answer)
            let settled = MailSortCheck.settle(rules: rules, rulesAsk: rulesAsk, reading: reading, machine: machine != nil, toReader: asked.toReader)
            #if DEBUG
            DebugState.mailSortLog.append("\(mail.subject): rules=\(rules.kind.rawValue) (\(rules.reason)) by=\(pick.outside ? pick.kind.rawValue : (pick.isApple ? "mac" : "local")) said=\(answer.replacingOccurrences(of: "\n", with: " / ").prefix(90)) -> \(settled.kind.rawValue) asks=\(settled.asks)")
            #endif
            sortStamp += 1
            guard settled.byModel else {
                return store.setRulesRead(mail.id, kind: rules.kind.rawValue, sure: rules.sure, asks: rulesAsk, version: MailSortCheck.version) ? .moved : .same
            }
            // Where you decided the kind, the model's kind does not count. Its word on answering still does,
            // unless a machine sent the mail: that never waits for an answer.
            let yours = ["you", "sender"].contains(store.kindBy(mail.id))
            let asks = yours ? (machine == nil && (reading?.reply ?? (rulesAsk && asked.toReader))) : settled.asks
            return store.setRead(mail.id, kind: settled.kind.rawValue, asks: asks, why: settled.why, version: MailSortCheck.version) ? .moved : .same
        } catch is MailSortRefused {
            // Not this mail: it keeps the rules' guess, and is not handed to the model again and again.
            #if DEBUG
            DebugState.mailSortLog.append("refused \(mail.subject)")
            #endif
            return store.setRulesRead(mail.id, kind: rules.kind.rawValue, sure: rules.sure, asks: rulesAsk, version: MailSortCheck.version) ? .moved : .same
        } catch {
            #if DEBUG
            DebugState.mailSortLog.append("error \(mail.subject): \(error)")
            #endif
            return .failed
        }
    }

    /// Mail you sorted by hand that is most like this one: the same sender first, then the same company, then the
    /// newest. What goes to a model outside this Mac holds only mail of accounts that allow just that.
    ///
    /// The Mac's own model is small: shown mail of other senders, it starts to talk about that mail. It gets only
    /// what you did with this sender and this company.
    private func examples(for mail: MailRow, outside: Bool, small: Bool) -> [MailSortCheck.Example] {
        if sortExamples == nil { sortExamples = store.handSorted(limit: 60) }
        var all = (sortExamples ?? []).filter { $0.id != mail.id }
        if outside { all = all.filter { row in account(row.account).map { $0.claude && $0.sortOutside } ?? false } }
        let address = mail.from.address.lowercased()
        let domain = mail.from.domain.lowercased()
        let near = all.filter { $0.from.address.lowercased() == address } + all.filter { $0.from.address.lowercased() != address && $0.from.domain.lowercased() == domain }
        var picked: [MailSortCheck.Example] = []
        var seen: Set<String> = []
        for row in (small ? near : near + all) where picked.count < (small ? 3 : 6) {
            guard let kind = MailKind(rawValue: row.kind), MailSortCheck.kinds.contains(kind) else { continue }
            guard seen.insert(row.from.address.lowercased() + "|" + row.kind).inserted else { continue }
            picked.append(MailSortCheck.Example(from: row.from, subject: row.subject, kind: kind))
        }
        return picked
    }

    /// Mail you sent to addresses nobody reads (a no-reply address, a list server's) is never waited on. The
    /// addresses say that at once, so no model is asked.
    private func settleSentToMachines() {
        let accounts = readable()
        guard !accounts.isEmpty else { return }
        let since = Date().addingTimeInterval(-Self.sentDays * 86400)
        var changed = false
        // By address only, so no mail text is opened for this: it runs when Kea starts.
        for mail in store.sentToRead(since: since, version: MailSortCheck.version, accounts: accounts, limit: 400) where Self.toMachine(mail) {
            if mail.asks { changed = true }
            store.setSentRead(mail.id, waits: false, why: "", version: MailSortCheck.version)
        }
        if changed { reloadSoon() }
    }

    private static func toMachine(_ mail: MailRow) -> Bool {
        MailSort.sentToMachine(to: mail.to + mail.cc)
    }

    /// A model reads the mail you sent and says whether you wait for an answer. "Waiting on Others" goes by it.
    private func readSent(away: Set<String>) async {
        var failed = 0
        var skipped: Set<Int64> = []
        while !Task.isCancelled {
            let accounts = readable(without: away)
            guard !accounts.isEmpty, prefs.smartOnMac else { return }
            let since = Date().addingTimeInterval(-Self.sentDays * 86400)
            let batch = store.sentToRead(since: since, version: MailSortCheck.version, accounts: accounts, limit: 8 + skipped.count).filter { !skipped.contains($0.id) }
            guard !batch.isEmpty else { return }
            var changed = false
            for mail in batch {
                guard !Task.isCancelled, prefs.smartOnMac else { return }
                let text = MailSmart.words(of: mail, limit: 1200)
                if Self.toMachine(mail) {
                    if mail.asks { changed = true }
                    store.setSentRead(mail.id, waits: false, why: "", version: MailSortCheck.version)
                    continue
                }
                guard !text.isEmpty, let pick = sorter(for: mail.account, length: text.count + 600), pick.outside || !Self.macIsBusy else {
                    skipped.insert(mail.id)
                    continue
                }
                do {
                    let prompt = MailSortCheck.sentPrompt(to: mail.to + mail.cc, subject: mail.subject, text: text)
                    let answer = pick.isApple
                        ? try await AppModel.shared.onDevice.sentMail(prompt, instructions: MailSortCheck.sentRules + MailSmart.guardLine)
                        : try await AIHub.shared.run(pick, system: MailSortCheck.sentInstructions + MailSmart.guardLine, prompt: prompt)
                    failed = 0
                    #if DEBUG
                    DebugState.mailSortLog.append("sent \(mail.subject): said=\(answer.replacingOccurrences(of: "\n", with: " / ").prefix(90))")
                    #endif
                    if let said = MailSortCheck.waits(in: answer) {
                        if said.waits != mail.asks { changed = true }
                        store.setSentRead(mail.id, waits: said.waits, why: said.why, version: MailSortCheck.version)
                    } else {
                        store.markRead([mail.id], version: MailSortCheck.version)
                    }
                } catch is MailSortRefused {
                    store.markRead([mail.id], version: MailSortCheck.version)
                } catch {
                    failed += 1
                    skipped.insert(mail.id)
                    if failed >= 3 { return }
                }
                try? await Task.sleep(nanoseconds: pick.outside ? 120_000_000 : 700_000_000)
            }
            if changed { reloadSoon() }
        }
    }

    /// New mail is read by a model before Kea decides whether to tell you about it, for a few seconds at most.
    /// What is not read by then is told about by the rules' guess, and read a little later.
    func readNew(_ ids: [Int64], within seconds: Double = 8) async {
        guard prefs.smartOnMac else { return }
        let rows = ids.prefix(5).compactMap { store.message(id: $0) }
            .filter { !$0.mine && $0.role == "inbox" && $0.hasBody && $0.kind != "code" && !store.sortNote($0.id).read }
        guard !rows.isEmpty else { return }
        let mine = SortFlag()
        Task {
            for row in rows { _ = await self.sortRead(row) }
            mine.done = true
        }
        // Until our own reading is over, and that of the background reader when it got to one of them first.
        let until = Date().addingTimeInterval(seconds)
        while Date() < until, !mine.done || rows.contains(where: { sortReading.contains($0.id) }) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        reloadSoon()
    }

    /// Every mail of the last weeks is read by a model once more: after you changed who sorts, or when the lists look wrong.
    /// What you sorted by hand keeps its group.
    func sortAgain() {
        store.readAgain(since: Date().addingTimeInterval(-Self.sortDays * 86400))
        sortExamples = nil
        sortRestUntil = .distantPast
        if sorting == nil { sortSoon() }
        AppModel.shared.toast(sorting == nil ? "No model can read your mail right now" : "Reading your mail again")
    }

    /// Older mail that waits for the power cable before a model on this Mac reads it.
    var sortHeld: Int {
        guard prefs.smartOnMac, Self.onBattery else { return 0 }
        let near = readable().filter { sorter(for: $0)?.outside != true }
        let version = MailSortCheck.version
        return store.toReadCount(since: Date().addingTimeInterval(-Self.sortDays * 86400), version: version, accounts: near)
            - store.toReadCount(since: Date().addingTimeInterval(-Self.batteryDays * 86400), version: version, accounts: near)
    }

    /// Who sorts, in a few words for Settings.
    var sortWho: String {
        guard prefs.smartOnMac else { return "Off. Kea sorts by simple rules only." }
        let picks = accounts.compactMap { sorter(for: $0.id) }
        guard !picks.isEmpty else { return "Needs Apple Intelligence on this Mac, or a model from Settings › AI. Until then Kea sorts by simple rules." }
        let far = picks.filter(\.outside)
        let near = picks.first { !$0.outside }.map { $0.isApple ? "the Mac’s own model" : "your local model" } ?? "a model on this Mac"
        if far.isEmpty { return "Each mail is read by \(near), which says what it is and if it needs your answer." }
        let name = far[0].kind.short
        if far.count == accounts.count { return "Each mail is read by \(name), which says what it is and if it needs your answer." }
        return "Each mail is read by a model: \(name) for \(far.count) of \(accounts.count) accounts, \(near) for the rest."
    }

    /// The groups a mail can be put in by hand, in the sidebar's order.
    static let sortKinds = ["person", "receipt", "travel", "newsletter", "code", "notification", "promotion"]

    /// Puts conversations in a group by hand. The rules and the model leave them there.
    func sort(_ rows: [MailThreadRow], as kind: String) {
        var ids: [Int64] = []
        for row in rows {
            ids += store.messages(thread: row.latest.thread, account: row.latest.account).filter { !$0.mine && $0.role == "inbox" }.map(\.id)
        }
        guard !ids.isEmpty else { return }
        store.setKind(kind, by: "you", ids: ids)
        // The model learns from this the next time it reads mail.
        sortExamples = nil
        sortStamp += 1
        reload()
        let name = MailPlace.kind(kind).title
        AppModel.shared.toast(rows.count == 1 ? "Moved to \(name)" : "Moved \(rows.count) conversations to \(name)")
    }

    /// Mail from this sender always goes to one group, the mail that is here already too. Nil ends the rule.
    func sortSender(_ person: MailPerson, as kind: String?) {
        store.setSenderKind(person.address, kind: kind)
        senderKindsStamp += 1
        reload()
        if let kind {
            AppModel.shared.toast("Mail from \(person.shown) now always goes to \(MailPlace.kind(kind).title)")
        } else {
            AppModel.shared.toast("Kea sorts mail from \(person.shown) by itself again")
            sortSoon()
        }
    }
}

/// "Move to Group" for a mail row: once, or always for its sender.
struct MailSortMenu: View {
    let rows: [MailThreadRow]
    private let mail = MailModel.shared

    var body: some View {
        if let first = rows.first, rows.allSatisfy({ $0.latest.role == "inbox" && !$0.latest.mine }) {
            Menu("Move to Group") {
                ForEach(MailModel.sortKinds, id: \.self) { kind in
                    Button(MailPlace.kind(kind).title) { mail.sort(rows, as: kind) }
                        .disabled(rows.count == 1 && first.latest.kind == kind)
                }
            }
            if rows.count == 1 {
                let sender = first.latest.from
                let now = mail.store.senderKind(sender.address)
                Menu("Always Move Mail from \(sender.shown) to") {
                    ForEach(MailModel.sortKinds.filter { $0 != "code" }, id: \.self) { kind in
                        Toggle(MailPlace.kind(kind).title, isOn: Binding(get: { now == kind }, set: { mail.sortSender(sender, as: $0 ? kind : nil) }))
                    }
                    if now != nil {
                        Divider()
                        Button("Let Kea Decide Again") { mail.sortSender(sender, as: nil) }
                    }
                }
            }
        }
    }
}

/// Settings › Mail: the senders whose mail the person always sends to one group.
struct MailSenderRules: View {
    private let mail = MailModel.shared

    var body: some View {
        let _ = mail.senderKindsStamp
        let rules = mail.store.senderKinds()
        Section {
            if rules.isEmpty {
                Text("None yet. Right-click a mail and choose “Always Move Mail from … to”.").foregroundStyle(.secondary)
            }
            ForEach(rules, id: \.address) { rule in
                LabeledContent {
                    HStack(spacing: 8) {
                        Picker("", selection: Binding(get: { rule.kind }, set: { mail.sortSender(MailPerson(name: "", address: rule.address), as: $0) })) {
                            ForEach(MailModel.sortKinds.filter { $0 != "code" }, id: \.self) { Text(MailPlace.kind($0).title).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        Button("Remove") { mail.sortSender(MailPerson(name: "", address: rule.address), as: nil) }
                    }
                } label: {
                    Text(rule.address)
                }
            }
        } header: {
            Text("Senders you sorted")
        } footer: {
            Text("Mail from these senders skips Kea’s own sorting. Everything else is read by a model, which also learns from the mail you move by hand.")
        }
    }
}

/// Set when a piece of work is over.
@MainActor final class SortFlag {
    var done = false
}

/// Under a conversation's facts: the group its newest mail is in, and why.
struct MailSortLine: View {
    let message: MailRow
    private let mail = MailModel.shared

    var body: some View {
        let _ = mail.sortStamp
        let note = mail.store.sortNote(message.id)
        let place = MailPlace.kind(message.kind)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: place.symbol).font(.system(size: 10, weight: .medium))
            Text(verbatim: Self.words(group: place.title, kind: message.kind, by: note.by, why: note.why, read: note.read, asks: message.asks))
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .help("Wrong group? Right-click the mail in the list and choose Move to Group. Kea learns from it.")
    }

    /// "Receipts · Invoice for an order, with a total"
    static func words(group: String, kind: String, by: String, why: String, read: Bool, asks: Bool) -> String {
        var parts = [group]
        switch by {
        case "you": parts.append("You put it here")
        case "sender": parts.append("Your rule for this sender")
        case "model" where !why.isEmpty: parts.append(why)
        case "model": parts.append("Sorted by a model")
        default: parts.append(kind == "code" || read ? "Sorted by Kea’s rules" : "A first guess, not read by a model yet")
        }
        if asks, kind == "person" { parts.append("Waits for your answer") }
        return parts.joined(separator: " · ")
    }
}
