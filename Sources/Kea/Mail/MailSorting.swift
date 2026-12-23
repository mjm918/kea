import AppKit
import KeaCore
import SwiftUI

/// A model on this Mac takes a second look at mail the rules only guessed about, and the person can sort mail
/// by hand, once or always for a sender.
extension MailModel {
    /// How far back old mail gets its second look.
    static let sortDays = 60.0

    /// Looks at mail the rules were unsure about, newest first, one at a time, in the background. Nobody asked
    /// for this, so only a model on this Mac does it: no mail text leaves the Mac. Each mail is read once and
    /// the answer is saved with it.
    func sortSoon() {
        guard sorting == nil, prefs.smartOnMac, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        guard AIHub.shared.pick(job: .sort, length: 0, outsideAllowed: false) != nil else { return }
        sorting = Task { [weak self] in
            defer { self?.sorting = nil }
            let since = Date().addingTimeInterval(-Self.sortDays * 86400)
            var failed = 0
            var skipped: Set<Int64> = []
            while !Task.isCancelled, let self {
                let batch = self.store.unsorted(since: since, limit: 12 + skipped.count).filter { !skipped.contains($0.id) }
                guard !batch.isEmpty else { return }
                var moved = false
                for mail in batch {
                    guard !Task.isCancelled, self.prefs.smartOnMac else { return }
                    guard let raw = self.store.raw(id: mail.id) else { skipped.insert(mail.id); continue }
                    let rules = MailDigest.sorted(raw, row: mail, own: self.ownAddresses)
                    // Clear cases stop at the rules. So does mail from someone you have written to: that is a person.
                    let known = rules.kind == .person && self.store.haveWritten(to: mail.from.address)
                    if rules.sure || rules.kind == .code || known {
                        self.store.setKind(mail.kind, by: "rule", ids: [mail.id])
                        continue
                    }
                    let text = MailSmart.words(of: mail, limit: 1400)
                    guard let pick = AIHub.shared.pick(job: .sort, length: text.count, outsideAllowed: false), !pick.outside else { return }
                    do {
                        let listMail = MailDigest.isListMail(mail)
                        let answer = try await AIHub.shared.run(
                            pick, system: MailSortCheck.instructions + MailSmart.guardLine,
                            prompt: MailSortCheck.prompt(from: mail.from, subject: mail.subject, listMail: listMail, guess: rules.kind, text: text))
                        failed = 0
                        let kind = MailSortCheck.settle(rules: rules, answer: answer, listMail: listMail)
                        #if DEBUG
                        DebugState.mailSortLog.append("\(mail.subject): rules=\(rules.kind.rawValue) (\(rules.reason)) model=\(answer.prefix(30)) -> \(kind.rawValue)")
                        #endif
                        // The person may have sorted it while the model read.
                        if self.store.kindBy(mail.id).isEmpty {
                            self.store.setKind(kind.rawValue, by: "model", ids: [mail.id])
                            if kind.rawValue != mail.kind { moved = true }
                        }
                    } catch {
                        // A mail the model will not read keeps the rules' guess for now. When it refuses again and
                        // again it is busy or off: the rest waits for the next new mail.
                        failed += 1
                        skipped.insert(mail.id)
                        #if DEBUG
                        DebugState.mailSortLog.append("error \(mail.subject): \(error)")
                        #endif
                        if failed >= 3 { return }
                    }
                    // A breath between mails: the model is heavy, and the Mac has other work.
                    try? await Task.sleep(nanoseconds: 700_000_000)
                }
                if moved { self.reloadSoon() }
            }
        }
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
            Text("Mail from these senders skips Kea’s own sorting. For everything else the rules go first, and the model on this Mac reads the mail they are unsure about.")
        }
    }
}
