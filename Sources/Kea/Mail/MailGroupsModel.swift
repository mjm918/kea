import AppKit
import KeaCore
import SwiftUI

/// Groups in the Mail sidebar: the five sorts of mail Kea knows by itself, and the ones a person made by saying
/// what goes in them. A group is a view on the inbox. Its mail is never moved on the server by being in a group.
extension MailModel {
    /// The sorts of mail Kea knows by itself, in the order they show.
    static let builtInKinds = ["person", "receipt", "travel", "newsletter", "code"]

    /// How far back the Mac's model reads mail for a group at any time. Older mail is read too, while the Mac is
    /// on power and has room for it.
    static let judgeDays = 60.0

    func group(_ id: String) -> MailGroup? { prefs.groups.first { $0.id == id } }

    /// Tells the saved mail which groups are kept out of the inbox lists.
    func syncGroupsOut() {
        store.setGroupsOut(prefs.groups.filter(\.keepOut).map(\.id) + prefs.kindsOut.map { "kind:" + $0 })
    }

    /// Once the saved mail is open: mail that is gone leaves its groups, and every group looks at the whole inbox
    /// again, off the main thread. Nothing is taken out of a group here.
    func startGroups() {
        syncGroupsOut()
        store.pruneGroupMail()
        let groups = prefs.groups
        guard !groups.isEmpty else { return }
        let store = store
        Task.detached(priority: .utility) {
            let all = store.inboxMail()
            for group in groups { store.addGroupMail(group.id, ids: all.filter { group.rule.matches($0) }.map(\.id)) }
            let stuck = groups.filter { MailGroupReader.isTangled($0.rule) && store.count(.group($0.id)) == 0 }
            await MainActor.run {
                MailModel.shared.reloadSoon()
                MailModel.shared.readAgain(stuck)
            }
        }
    }

    /// Groups that are empty because of how their words were read (see `MailGroupReader.untangled`): the words are
    /// read once more. With no model ready it waits for the next start.
    private func readAgain(_ groups: [MailGroup]) {
        guard !groups.isEmpty, MailGroupDraft.canRead else { return }
        let store = store
        Task { [weak self] in
            for group in groups {
                let (answer, _) = await MailGroupDraft.ask(MailGroupReader.prompt(said: group.said, changing: nil))
                let rule = MailGroupReader.rule(from: answer, said: group.said) ?? MailGroupReader.untangled(group.rule)
                let ids = await Task.detached(priority: .utility) { store.inboxMail().filter { rule.matches($0) }.map(\.id) }.value
                // Changed or removed by hand meanwhile: that counts.
                guard let self, var now = self.group(group.id), now.rule == group.rule else { continue }
                now.rule = rule
                self.saveGroup(now, holding: ids)
            }
        }
    }

    /// Mail that came in, or got its text, since the last look joins the groups it fits. Cheap: it runs on every reload.
    func groupNewMail() {
        sortSoon()
        guard !prefs.groups.isEmpty else { return }
        let stamp = store.groupStamp()
        guard stamp != groupStamp else { return }
        groupStamp = stamp
        let fresh = store.inboxMail(limit: 400)
        for group in prefs.groups where !group.rule.any.isEmpty {
            store.addGroupMail(group.id, ids: fresh.filter { group.rule.matches($0) }.map(\.id))
        }
        judgeSoon()
    }

    /// A new group, or a changed one. `holding` is the mail its rule takes, when the card counted it already.
    func saveGroup(_ group: MailGroup, holding ids: [Int64]? = nil) {
        if let index = prefs.groups.firstIndex(where: { $0.id == group.id }) {
            let ruleChanged = prefs.groups[index].rule != group.rule
            prefs.groups[index] = group
            if ruleChanged { fill(group, holding: ids) }
        } else {
            prefs.groups.append(group)
            fill(group, holding: ids)
        }
        syncGroupsOut()
        reload()
    }

    private func fill(_ group: MailGroup, holding ids: [Int64]?) {
        store.clearJudged(group.id)
        store.setGroupMail(group.id, ids: ids ?? store.inboxMail().filter { group.rule.matches($0) }.map(\.id))
        judgeSoon()
    }

    /// Takes a group off the sidebar. Its mail stays where it is.
    func removeGroup(_ id: String) {
        if place == .group(id) { place = .inbox(nil) }
        prefs.groups.removeAll { $0.id == id }
        store.removeGroup(id)
        syncGroupsOut()
        reload()
    }

    func setKeepOut(_ on: Bool, place: MailPlace) {
        switch place {
        case .group(let id):
            guard let index = prefs.groups.firstIndex(where: { $0.id == id }) else { return }
            prefs.groups[index].keepOut = on
        case .kind(let kind):
            prefs.kindsOut.removeAll { $0 == kind }
            if on { prefs.kindsOut.append(kind) }
        default: return
        }
        syncGroupsOut()
        reload()
    }

    func keepsOut(_ place: MailPlace) -> Bool {
        switch place {
        case .group(let id): group(id)?.keepOut == true
        case .kind(let kind): prefs.kindsOut.contains(kind)
        default: false
        }
    }

    /// "" for as usual, "always" or "never".
    func notice(of place: MailPlace) -> String {
        switch place {
        case .group(let id): group(id)?.notice ?? ""
        case .kind(let kind): prefs.kindNotice[kind] ?? ""
        default: ""
        }
    }

    func setNotice(_ notice: String, place: MailPlace) {
        switch place {
        case .group(let id):
            guard let index = prefs.groups.firstIndex(where: { $0.id == id }) else { return }
            prefs.groups[index].notice = notice
        case .kind(let kind):
            prefs.kindNotice[kind] = notice.isEmpty ? nil : notice
        default: break
        }
    }

    /// What the groups of a new mail say about telling you: "never" from any of them wins, then "always".
    func noticeWish(for row: MailRow) -> String {
        var wishes = store.groups(of: row.id).compactMap { group($0)?.notice }
        if let kind = prefs.kindNotice[row.kind] { wishes.append(kind) }
        if wishes.contains("never") { return "never" }
        return wishes.contains("always") ? "always" : ""
    }

    // MARK: One thing for all mail of a group

    func markAllRead(_ place: MailPlace) {
        let count = readAll(in: place)
        AppModel.shared.toast(count == 0 ? "Nothing was unread" : (count == 1 ? "Marked 1 mail as read" : "Marked \(count) mails as read"))
    }

    func archiveAll(_ place: MailPlace) {
        let count = fileAll(in: place, to: "archive")
        AppModel.shared.toast(count == 0 ? "Nothing to archive" : (count == 1 ? "Archived 1 conversation" : "Archived \(count) conversations"))
    }

    /// Asks first, with the number. The mail goes to Trash, from where it can be put back.
    func trashAll(_ place: MailPlace, asking: Bool = true) {
        guard let query = query(for: place) else { return }
        let count = store.count(query)
        guard count > 0 else { AppModel.shared.toast("Nothing to delete"); return }
        if asking {
            let alert = NSAlert()
            alert.messageText = count == 1 ? "Move 1 conversation in \(place.title) to Trash?" : "Move all \(count) conversations in \(place.title) to Trash?"
            alert.informativeText = "They go to the Trash of their accounts. You can move them back from there."
            alert.addButton(withTitle: "Move to Trash")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let moved = fileAll(in: place, to: "trash")
        AppModel.shared.toast(moved == 1 ? "Moved 1 conversation to Trash" : "Moved \(moved) conversations to Trash")
    }

    /// Deletes everything in Trash or Junk for good. Asks first, with the number.
    func empty(_ place: MailPlace, asking: Bool = true) {
        guard case .role(let role) = place, role == "trash" || role == "junk", let query = query(for: place) else { return }
        let gone = store.mails(query).filter { $0.role == role }
        let count = store.count(query)
        guard !gone.isEmpty else { AppModel.shared.toast("\(place.title) is already empty"); return }
        let touched = Set(gone.map(\.account))
        let here = touched.filter { keepsFoldersHere($0) }
        if asking {
            let alert = NSAlert()
            alert.messageText = count == 1 ? "Delete the 1 conversation in \(place.title) for good?" : "Delete all \(count) conversations in \(place.title) for good?"
            if here.isEmpty {
                alert.informativeText = "They are removed from the server too. This cannot be undone."
            } else if here.count == touched.count {
                alert.informativeText = here.contains { account($0)?.popRemoveDeleted == true }
                    ? "They are deleted from this Mac, and their copies on the server are removed too. This cannot be undone."
                    : "They are deleted from this Mac. This cannot be undone. Copies that are still on the server stay there."
            } else {
                alert.informativeText = "This cannot be undone."
            }
            alert.addButton(withTitle: role == "trash" ? "Empty Trash" : "Empty Junk")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        for id in touched {
            let mails = gone.filter { $0.account == id }
            if keepsFoldersHere(id) {
                if account(id)?.popRemoveDeleted == true { store.popDoom(messages: mails.map(\.id)) }
            } else {
                for mail in mails { store.addPending(account: id, mailbox: mail.mailbox, uid: mail.uid, kind: "delete") }
            }
        }
        store.removeNow(ids: gone.map(\.id))
        for id in touched { push(id) }
        if let openID, !store.threads(query, limit: 400).contains(where: { $0.id == openID }), case .role(role) = self.place { self.openID = nil }
        reload()
        AppModel.shared.toast(role == "trash" ? "Trash is empty" : "Junk is empty")
    }

    /// Asks, then takes an account out of Kea. Its mail stays on the server.
    func askToRemove(_ account: MailAccount) {
        let alert = NSAlert()
        alert.messageText = "Remove \(account.name) from Kea?"
        alert.informativeText = account.isPOP
            ? "Its mail leaves this Mac. Mail that is still on the server stays there. Sent mail, folders and drafts that only exist in Kea are deleted."
            : "Its mail leaves this Mac and stays on the server. Drafts that only exist in Kea are deleted."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        remove(account)
    }

    // MARK: Groups the Mac's model fills

    /// Asks the Mac's model about every mail that a group with a question has not seen, newest first. One mail at
    /// a time, in the background. Mail text never leaves this Mac for this.
    func judgeSoon() {
        guard judging == nil, AppModel.shared.onDevice.ready, prefs.groups.contains(where: \.rule.needsModel) else { return }
        judging = Task { [weak self] in
            defer { self?.judging = nil }
            var failed = 0
            while !Task.isCancelled, let self {
                // Mail of the last weeks is read at any time. The old mail behind it can be a great deal: it waits
                // for the power cable, and for a Mac that is not hot or saving power.
                let recent = Date().addingTimeInterval(-Self.judgeDays * 86400)
                let since = Self.onBattery || Self.macIsBusy ? recent : Date.distantPast
                let asking = self.prefs.groups.filter(\.rule.needsModel)
                var asked = 0
                for group in asking {
                    for mail in self.store.unjudged(group: group.id, since: since, limit: 20) {
                        guard !Task.isCancelled, self.group(group.id)?.rule == group.rule else { break }
                        // Mail whose text is not here yet waits for it.
                        guard mail.hasBody || !mail.snippet.isEmpty else { continue }
                        var answer = ""
                        do {
                            answer = try await AppModel.shared.onDevice.rewrite(
                                MailGroupReader.judgePrompt(group.rule.judge, mail: mail, text: MailSmart.words(of: mail, limit: 1800)),
                                instructions: "You sort one mail. Answer with one word: yes or no." + MailSmart.guardLine)
                            failed = 0
                        } catch {
                            // One mail the model will not read is skipped. When it refuses again and again it is
                            // busy or off: the rest waits for the next new mail.
                            failed += 1
                            #if DEBUG
                            DebugState.mailJudgeLog.append("error \(mail.subject): \(error)")
                            #endif
                            if failed >= 3 { return }
                        }
                        #if DEBUG
                        DebugState.mailJudgeLog.append("\(mail.subject) -> \(answer.prefix(40))")
                        #endif
                        asked += 1
                        // A breath between mails: the model is heavy, and the Mac has other work. A longer one
                        // for old mail, which nobody waits for.
                        try? await Task.sleep(nanoseconds: mail.date < recent ? 1_500_000_000 : 700_000_000)
                        self.store.markJudged(group.id, ids: [mail.id])
                        if MailGroupReader.saysYes(answer) {
                            self.store.addGroupMail(group.id, ids: [mail.id])
                            self.reloadSoon()
                        }
                    }
                }
                if asked == 0 { return }
            }
        }
    }
}

/// A group being made or changed, in its card.
@MainActor @Observable
final class MailGroupDraft {
    /// The group being changed. Nil for a new one.
    let editing: String?
    var name = ""
    /// What goes in it, in the person's words.
    var said = ""
    /// A change, said in words.
    var more = ""
    var symbol = MailGroup.symbols[0]
    var rule = MailGroupRule()
    /// The words the rule was last read from.
    private(set) var readFrom = ""
    var busy = false
    var counting = false
    /// How many inbox mails the rule takes right now.
    var count: Int?
    var newest: [MailRow] = []
    private(set) var ids: [Int64]?
    /// Who turned the words into the rule: "mac", "local", or a provider's name.
    var reader = ""
    /// The last reading made no rule: the model's answer was not one.
    var unread = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var countTask: Task<Void, Never>?

    private var mail: MailModel { .shared }

    init() { editing = nil }

    init(changing group: MailGroup) {
        editing = group.id
        name = group.name
        said = group.said
        symbol = group.symbol
        rule = group.rule
        readFrom = group.said.trimmingCharacters(in: .whitespacesAndNewlines)
        recount()
    }

    private var wish: String { said.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The words changed since the rule was read: they are read first, before the group can be made.
    var needsReading: Bool { !wish.isEmpty && (wish != readFrom || rule.isEmpty) }
    var canMake: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && !rule.isEmpty && !busy && !needsReading }

    /// A rule that asks the model about each mail only works with Apple Intelligence on.
    var modelMissing: Bool { rule.needsModel && !AppModel.shared.onDevice.ready }

    /// No model can read the words: a group cannot be made or changed by saying so.
    var noReader: Bool {
        #if DEBUG
        // "(none)" stands for a Mac with no model at all.
        if let canned = DebugState.mailGroupAnswer { return canned == "(none)" }
        #endif
        return !Self.canRead
    }

    static var canRead: Bool { reader(for: 400) != nil }

    /// The model for sorting reads the wish. One outside this Mac only where an account lets such a model help with mail.
    private static func reader(for length: Int) -> AIPick? {
        AIHub.shared.pick(job: .sort, length: length, outsideAllowed: MailModel.shared.accounts.contains(where: \.claude))
    }

    /// Turns the words into a rule. With `change`, the line under the rule is read as a change to it.
    func read(change: Bool = false) {
        let words = (change ? more : said).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !busy else { return }
        let old: MailGroupRule? = change && !rule.isEmpty ? rule : nil
        busy = true
        task?.cancel()
        task = Task { [weak self] in
            let (answer, who) = await Self.ask(MailGroupReader.prompt(said: words, changing: old))
            guard let self, !Task.isCancelled else { return }
            self.busy = false
            // No rule came of it: what was there stays, and the card says why.
            guard let read = MailGroupReader.rule(from: answer, said: words, changing: old) else {
                self.unread = !who.isEmpty
                return
            }
            self.unread = false
            self.rule = read
            self.reader = who
            if change {
                self.said = self.wish.isEmpty ? words : self.wish + "\n" + words
                self.more = ""
            }
            self.readFrom = self.wish
            self.recount()
        }
    }

    /// A model reads the wish. Only the wish is sent, never a mail.
    /// - Returns: the answer, and who gave it. No name: there is no model to ask.
    static func ask(_ prompt: String) async -> (String?, String) {
        #if DEBUG
        if let canned = DebugState.mailGroupAnswer { return (canned.isEmpty ? nil : canned, "mac") }
        #endif
        guard let pick = reader(for: prompt.count) else { return (nil, "") }
        let text = try? await AIHub.shared.run(pick, system: MailGroupReader.instructions, prompt: prompt)
        return (text, pick.isApple ? "mac" : (pick.outside ? pick.kind.short : "local"))
    }

    /// Counts the inbox mail the rule takes, and keeps the newest three to show.
    func recount() {
        countTask?.cancel()
        guard !rule.any.isEmpty else {
            count = rule.needsModel ? nil : 0
            newest = []
            ids = rule.needsModel ? [] : nil
            counting = false
            return
        }
        counting = true
        let rule = rule
        let store = mail.store
        countTask = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { store.inboxMail().filter { rule.matches($0) } }.value
            guard let self, !Task.isCancelled else { return }
            self.ids = found.map(\.id)
            self.count = found.count
            self.newest = Array(found.prefix(3))
            self.counting = false
        }
    }

    func make() {
        guard canMake else { return }
        var group = editing.flatMap { mail.group($0) } ?? MailGroup(name: "")
        group.name = name.trimmingCharacters(in: .whitespaces)
        group.said = wish
        group.rule = rule
        group.symbol = symbol
        mail.saveGroup(group, holding: counting ? nil : ids)
        mail.grouping = nil
        if editing == nil { mail.place = .group(group.id) }
    }

    func close() {
        task?.cancel()
        countTask?.cancel()
        mail.grouping = nil
    }
}

/// The card for a group: its name, what goes in it in your words, how Kea reads that, and what fits right now.
struct MailGroupCard: View {
    @Bindable var model: MailGroupDraft
    @Environment(\.theme) private var theme
    @FocusState private var focus: Field?

    enum Field { case name, said, more }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.editing == nil ? "New Group" : "Edit Group").font(.system(size: 14, weight: .semibold))
            Text("Say which mail goes in it. Kea turns your words into a rule and keeps the group filled, with old mail and new.")
                .font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 4).fixedSize(horizontal: false, vertical: true)

            label("Name").padding(.top, 16)
            HStack(spacing: 8) {
                Menu {
                    ForEach(MailGroup.symbols, id: \.self) { symbol in
                        Button { model.symbol = symbol } label: { Image(systemName: symbol) }
                    }
                } label: {
                    Image(systemName: model.symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                        .frame(width: 34, height: 32)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("The group’s icon").accessibilityLabel("Icon")
                TextField("", text: $model.name, prompt: Text("YouTrack")).textFieldStyle(.plain).font(.system(size: 13))
                    .focused($focus, equals: .name)
                    .padding(.horizontal, 10).frame(height: 32)
                    .mailField(typing: focus == .name)
                    .onSubmit { focus = .said }
            }
            .padding(.top, 5)

            label("What goes in it").padding(.top, 14)
            TextField("", text: $model.said, prompt: Text("Put all the mail from YouTrack in here"), axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(2...5)
                .focused($focus, equals: .said)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .mailField(typing: focus == .said)
                .padding(.top, 5)
                .onSubmit { if model.needsReading { model.read() } }

            if model.noReader {
                note("exclamationmark.triangle.fill", "A group needs a model to read your words, and this Mac has none ready. Turn on Apple Intelligence in System Settings, or add a model in Kea’s Settings under AI.")
            } else if model.unread, !model.busy {
                note("exclamationmark.triangle.fill", "Kea could not make a rule from that. Say who the mail is from or which words it has, like “mail from YouTrack about builds”.")
            }

            if !model.rule.isEmpty { reading.padding(.top, 16) }

            HStack(spacing: 8) {
                if model.busy {
                    ProgressView().controlSize(.small)
                    Text("Reading that…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { model.close() }.buttonStyle(BarButtonStyle()).keyboardShortcut(.cancelAction)
                if model.needsReading {
                    Button("Read It") { model.read() }.buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction).disabled(model.busy || model.noReader)
                } else {
                    Button(model.editing == nil ? "Make Group" : "Save") { model.make() }
                        .buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction).disabled(!model.canMake)
                }
            }
            .padding(.top, 18)
        }
        .padding(22)
        .frame(maxWidth: 520)
        .mailFloat(radius: 16)
        .onAppear { focus = model.editing == nil ? .name : .said }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
    }

    /// How Kea reads the words, what fits now, and a line to change it by saying so.
    @ViewBuilder private var reading: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                label("How Kea reads that")
                Spacer()
                if !readerWords.isEmpty { Text(readerWords).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            Text(model.rule.words).font(.system(size: 13)).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .mailBox(radius: 10)
                .padding(.top, 5)
                .opacity(model.needsReading ? 0.45 : 1)

            if model.modelMissing {
                note("exclamationmark.triangle.fill", "This group asks the model about each mail, and Apple Intelligence is off on this Mac. It fills again when it is on.")
            } else if model.counting {
                Text("Counting…").font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 12)
            } else if let count = model.count, !model.rule.any.isEmpty {
                Text(fits(count)).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary).padding(.top, 12)
                if !model.newest.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(model.newest) { row in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(row.from.shown).font(.system(size: 12, weight: .medium)).lineLimit(1).frame(width: 130, alignment: .leading)
                                Text(row.subject.isEmpty ? "(no subject)" : row.subject).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                                Spacer(minLength: 6)
                                Text(MailFormat.short(row.date)).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12).frame(height: 26)
                        }
                    }
                    .padding(.vertical, 4)
                    .mailBox(radius: 10, lift: 0.7)
                    .padding(.top, 6)
                }
            } else if model.rule.needsModel {
                Text("Kea reads your mail with the model on this Mac, the newest first. Mail older than \(Int(MailModel.judgeDays)) days is read while the Mac is on power. The group fills while you work.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 12)
            }

            label("Change it by saying so").padding(.top, 14)
            HStack(spacing: 8) {
                TextField("", text: $model.more, prompt: Text("Also take mail about builds")).textFieldStyle(.plain).font(.system(size: 13))
                    .focused($focus, equals: .more)
                    .padding(.horizontal, 10).frame(height: 32)
                    .mailField(typing: focus == .more)
                    .onSubmit { model.read(change: true) }
                Button("Change") { model.read(change: true) }.buttonStyle(BarButtonStyle())
                    .disabled(model.busy || model.noReader || model.more.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.top, 5)
        }
    }

    private var readerWords: String {
        switch model.reader {
        case "mac": "Read on this Mac"
        case "local": "Read on this Mac, by your local model"
        case "": ""
        default: "Read by \(model.reader)"
        }
    }

    private func fits(_ count: Int) -> String {
        var words: String
        if count == 0 {
            words = "No mail in your inboxes fits this yet. If you expected some, say what is missing below."
        } else {
            words = count == 1 ? "1 mail fits." : "\(count) mails fit."
            if !model.newest.isEmpty { words += " The newest:" }
        }
        if model.rule.needsModel { words += " More may join as Kea reads each mail on this Mac." }
        return words
    }

    private func note(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(text).font(.system(size: 12)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 12)
    }
}

/// The right-click menu of a group in the sidebar: the five Kea knows, and the ones you made.
/// What a right click on an inbox offers. With one account "Inbox" stands for that account.
struct MailInboxMenu: View {
    /// Nil for All Inboxes.
    let account: String?
    private let mail = MailModel.shared

    var body: some View {
        let place = MailPlace.inbox(account)
        // The one account this row stands for.
        let one = account.flatMap { mail.account($0) } ?? (mail.accounts.count == 1 ? mail.accounts[0] : nil)
        Button("Mark All as Read") { mail.markAllRead(place) }
        Button("Get New Mail Now") { mail.refresh(account) }
        if let one {
            Button("New Message from This Account") { mail.compose(MailComposer(account: one.id)) }
        }
        Toggle("Show Unread Only", isOn: Binding(get: { mail.place == place && mail.filter == .unread }, set: { on in
            if !mail.searchText.isEmpty { mail.searchText = "" }
            mail.place = place
            mail.filter = on ? .unread : .all
        }))
        if let one {
            Divider()
            Picker("Tell Me About New Mail", selection: Binding(get: { one.quiet }, set: { quiet in
                var changed = one
                changed.quiet = quiet
                mail.update(changed)
            })) {
                Text("As Usual").tag(false)
                Text("Never").tag(true)
            }
            Divider()
            Button("Edit Account…") {
                mail.editing = one.id
                (NSApp.delegate as? AppDelegate)?.showSettings(pane: "mail")
            }
            Button("Remove Account…") { mail.askToRemove(one) }
        }
        Divider()
        Button("Add Account…") { mail.adding = MailAddModel() }
    }
}

/// What a right click on Sent, Archive, Junk or Trash offers.
struct MailFolderMenu: View {
    let role: String
    private let mail = MailModel.shared

    var body: some View {
        let place = MailPlace.role(role)
        Button("Mark All as Read") { mail.markAllRead(place) }
        if role == "trash" || role == "junk" {
            Divider()
            Button(role == "trash" ? "Empty Trash…" : "Empty Junk…") { mail.empty(place) }
        }
    }
}

struct MailGroupMenu: View {
    let place: MailPlace
    /// Starts renaming, in the row itself.
    var rename: () -> Void = {}
    private let mail = MailModel.shared

    var body: some View {
        Button("Mark All as Read") { mail.markAllRead(place) }
        Button("Archive All") { mail.archiveAll(place) }
        Button("Delete All…") { mail.trashAll(place) }
        Divider()
        Picker("Tell Me About New Mail", selection: Binding(get: { mail.notice(of: place) }, set: { mail.setNotice($0, place: place) })) {
            Text("As Usual").tag("")
            Text("Always").tag("always")
            Text("Never").tag("never")
        }
        // Mail from people is what the inbox is for.
        if place != .kind("person") {
            Toggle("Keep Out of Inbox", isOn: Binding(get: { mail.keepsOut(place) }, set: { mail.setKeepOut($0, place: place) }))
        }
        Divider()
        switch place {
        case .group(let id):
            if let group = mail.group(id) {
                Button("Edit Group…") { mail.grouping = MailGroupDraft(changing: group) }
                Button("Rename") { rename() }
                Menu("Change Icon") {
                    ForEach(MailGroup.symbols, id: \.self) { symbol in
                        Button {
                            var changed = group
                            changed.symbol = symbol
                            mail.saveGroup(changed)
                        } label: { Image(systemName: symbol) }
                    }
                }
                Divider()
                Button("Remove Group") { mail.removeGroup(id) }
            }
        case .kind(let kind):
            Button("Sort Mail Again") { mail.sortAgain() }
                .disabled(!mail.prefs.smartOnMac)
            Button("Hide") {
                if mail.place == place { mail.place = .inbox(nil) }
                mail.prefs.kindsHidden.append(kind)
            }
        default: EmptyView()
        }
        if !mail.prefs.kindsHidden.isEmpty {
            Button("Show Hidden Groups") { mail.prefs.kindsHidden = [] }
        }
    }
}
