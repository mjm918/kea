import SwiftUI
import AppKit
import KeaCore

/// An answer you send often, kept to drop into a mail with one click.
struct MailSavedReply: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var text: String
}

// MARK: - Rules in plain words

/// What came of reading a rule typed in plain words.
enum MailRuleRead: Equatable {
    /// It says which mail and what to do: ready to save.
    case rule(MailRule)
    /// It does not say what to do with the mail.
    case noDoing
    /// It does not say which mail.
    case noMail
    /// The model gave no usable answer.
    case noAnswer
    /// There is no model to read it.
    case noModel
}

extension MailModel {
    /// The sorts of mail a rule can move to, with Kea's own names for them.
    static var ruleGroups: [(kind: String, title: String)] {
        MailSortCheck.kinds.map { ($0.rawValue, MailPlace.kind($0.rawValue).title) }
    }

    /// The model that reads a rule. One outside this Mac only where an account lets such a model help with mail.
    /// Only the rule's own words are sent, never a mail.
    static func ruleReader(for length: Int = 1500) -> AIPick? {
        #if DEBUG
        // "(none)" stands for a Mac with no model at all.
        if let canned = DebugState.mailRuleAnswer { return canned == "(none)" ? nil : .apple }
        #endif
        return AIHub.shared.pick(job: .sort, length: length, outsideAllowed: MailModel.shared.accounts.contains(where: \.claude))
    }

    /// One of the two questions about a rule, to the model that reads rules.
    /// - Parameter doing: the second question, what to do with the mail. Otherwise the first: which mail.
    static func askAboutRule(_ pick: AIPick, _ said: String, doing: Bool) async -> String? {
        #if DEBUG
        // "rule|answer|<which json>|<doing json>" stands in for both answers.
        if let canned = DebugState.mailRuleAnswer {
            let parts = canned.components(separatedBy: "}|{")
            guard parts.count == 2 else { return nil }
            return doing ? "{" + parts[1] : parts[0] + "}"
        }
        #endif
        let prompt = MailRuleReader.prompt(said: String(said.prefix(500)))
        let instructions = doing ? MailRuleReader.doInstructions(groups: ruleGroups) : MailRuleReader.whichInstructions
        return await inTime {
            if pick.isApple {
                return doing ? try? await OnDeviceModel.mailRuleDoes(prompt, instructions: instructions)
                             : try? await OnDeviceModel.mailRuleWhich(prompt, instructions: instructions)
            }
            return try? await AIHub.shared.run(pick, system: instructions, prompt: prompt)
        }
    }

    /// A model reads what was typed into a rule: which mail, and what to do with it. Kea keeps no lists of
    /// words for this. The rule is read once, here. After that it runs on new mail with no model.
    /// - Parameter onThisMac: the words may only be read by a model on this Mac: they were not sent off by a click.
    func readRule(_ said: String, onThisMac: Bool = false) async -> MailRuleRead {
        let typed = said.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, let pick = Self.ruleReader(), !(onThisMac && pick.outside) else { return .noModel }
        // Two short questions: a small model answers one thing well and two things badly.
        guard let which = MailRuleReader.which(fromModel: await Self.askAboutRule(pick, typed, doing: false), said: typed),
              let doing = MailRuleReader.acts(fromModel: await Self.askAboutRule(pick, typed, doing: true), said: typed, groups: Self.ruleGroups) else { return .noAnswer }
        let read = MailRuleReader.rule(which: which, doing: doing)
        let acts = read.acts.filter(MailRuleReader.isKnown)
        if read.when.isEmpty { return .noMail }
        if acts.isEmpty { return .noDoing }
        return .rule(MailRule(said: typed, when: read.when, acts: acts))
    }

    func addRule(_ rule: MailRule) {
        guard !rule.when.isEmpty, !rule.when.needsModel, rule.acts.contains(where: MailRuleReader.isKnown) else { return }
        prefs.rules.append(rule)
    }

    /// What a rule does, with Kea's own names for the sorts of mail.
    func does(_ rule: MailRule) -> String { rule.does { MailPlace.kind($0).title } }

    /// Runs the rules over mail that just came in, before anything is shown or said about it.
    func applyRules(to ids: [Int64]) {
        let rules = prefs.rules.filter { $0.on && !$0.when.isEmpty }
        guard !rules.isEmpty else { return }
        var pushes = Set<String>()
        for id in ids {
            guard let row = store.message(id: id), !row.mine, row.role == "inbox" || row.role.isEmpty else { continue }
            var acts: [String] = []
            for rule in rules where rule.when.matches(row) {
                for act in rule.acts where MailRuleReader.isKnown(act) && !acts.contains(act) { acts.append(act) }
            }
            guard !acts.isEmpty else { continue }
            #if DEBUG
            DebugState.mailNotes.append("rule | \(row.subject) | \(acts.joined(separator: ","))")
            #endif
            if acts.contains("quiet") { ruleQuiet.insert(id) } else if acts.contains("loud") { ruleLoud.insert(id) }
            if let kind = acts.first(where: { $0.hasPrefix("kind:") }) { store.setKind(String(kind.dropFirst(5)), by: "you", ids: [id]) }
            let here = keepsFoldersHere(row.account)
            for (act, flag) in [("read", "\\Seen"), ("flag", "\\Flagged")] where acts.contains(act) {
                store.setFlag(flag, on: true, ids: [id])
                if !here { store.addPending(account: row.account, mailbox: row.mailbox, uid: row.uid, kind: "flag+", argument: flag) }
            }
            if let role = acts.contains("trash") ? "trash" : (acts.contains("archive") ? "archive" : nil),
               let target = store.mailbox(account: row.account, role: role) ?? (role == "archive" ? store.mailbox(account: row.account, role: "all") : nil),
               target.path != row.mailbox {
                if here {
                    store.moveLocal(ids: [id], to: target.path)
                } else {
                    store.addPending(account: row.account, mailbox: row.mailbox, uid: row.uid, kind: "move", argument: target.path)
                    store.removeNow(ids: [id])
                }
            }
            if !here { pushes.insert(row.account) }
        }
        for account in pushes { push(account) }
    }
}

/// Settings › Mail: the rules, and a field to write a new one.
struct MailRulesSettings: View {
    @Bindable private var mail = MailModel.shared
    @State private var said = ""
    /// What the model read, and the words it read it from.
    @State private var read: (from: String, result: MailRuleRead)?
    /// When that reading came on screen. Return adds a rule only after it could be seen.
    @State private var readAt = Date.distantPast
    @State private var busy = false
    @State private var task: Task<Void, Never>?

    private var typed: String { said.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The rule that was read from the words as they stand now.
    private var ready: MailRule? {
        if let read, read.from == typed, case .rule(let rule) = read.result { return rule }
        return nil
    }
    private var noReader: Bool { MailModel.ruleReader() == nil }

    var body: some View {
        Section {
            ForEach($mail.prefs.rules) { $rule in
                LabeledContent {
                    HStack(spacing: 10) {
                        Toggle("", isOn: $rule.on).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        Button("Remove") { mail.prefs.rules.removeAll { $0.id == rule.id } }
                    }
                } label: {
                    Text(rule.said)
                    Text(rule.when.words + " " + mail.does(rule) + ".")
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("New rule").font(.system(size: 12)).foregroundStyle(.secondary)
                TextField("", text: $said, prompt: Text("Like: when mail from YouTrack comes, mark it read and skip the notice"), axis: .vertical)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...3)
                    .onSubmit {
                        // A reading that came on screen this very moment was not seen yet: Return does not add it.
                        if ready == nil { readNow() } else if Date().timeIntervalSince(readAt) >= 1.5 { add() }
                    }
                HStack(alignment: .firstTextBaseline) {
                    Text(reading).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    Button("Read It", action: readNow).disabled(typed.isEmpty || busy || noReader || read?.from == typed)
                    Button("Add Rule", action: add).disabled(ready == nil)
                }
            }
        } header: {
            Text("Rules")
        } footer: {
            Text("A model reads a rule once, when you add it. After that the rule runs on new mail as it comes in, on this Mac, with no model. It can mark as read, skip or always show the notice, flag, archive, move to Trash, or move to one of the sorts like Receipts.")
        }
        .onChange(of: said) { _, _ in typedOn() }
        .onDisappear { task?.cancel() }
        #if DEBUG
        .onAppear { if said.isEmpty, !DebugState.mailRuleTyped.isEmpty { said = DebugState.mailRuleTyped } }
        #endif
    }

    /// The line under the field: what Kea understood, or what is missing.
    private var reading: String {
        if typed.isEmpty { return "Say which mail, then what to do with it." }
        if noReader { return "A rule needs a model to read your words, and this Mac has none ready. Turn on Apple Intelligence in System Settings, or add a model in Kea’s Settings under AI." }
        if busy { return "Reading your rule…" }
        guard let read, read.from == typed else { return "Click Read It, and Kea shows what the rule will do before you add it." }
        switch read.result {
        case .rule(let rule): return rule.when.words + " " + mail.does(rule) + "."
        case .noDoing: return "Kea did not find what to do. Try “mark it read”, “skip the notice”, “flag it”, “archive it” or “move it to Receipts”."
        case .noMail: return "Kea did not find which mail. Say who it is from, or a word in its subject."
        case .noAnswer: return "The model gave no answer this time. Change the words a little, or click Read It again."
        case .noModel: return "A rule needs a model to read your words, and this Mac has none ready."
        }
    }

    /// The words changed. A model on this Mac reads them when the typing stops. One outside this Mac is asked
    /// only on Read It or Return, so half-typed words are not sent out.
    private func typedOn() {
        task?.cancel()
        busy = false
        if read?.result == .noAnswer { read = nil }
        guard !typed.isEmpty, read?.from != typed, let pick = MailModel.ruleReader(), !pick.outside else { return }
        let words = typed
        task = Task {
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, words == typed else { return }
            await readIt(words, onThisMac: true)
        }
    }

    private func readNow() {
        guard !typed.isEmpty, !noReader else { return }
        task?.cancel()
        let words = typed
        if read?.from == words, read?.result == .noAnswer { read = nil }
        task = Task { await readIt(words) }
    }

    private func readIt(_ words: String, onThisMac: Bool = false) async {
        busy = true
        let result = await mail.readRule(words, onThisMac: onThisMac)
        guard !Task.isCancelled, words == typed else { return }
        busy = false
        // The model on this Mac went away while the words were typed: they wait for Read It.
        if onThisMac, result == .noModel { return }
        read = (words, result)
        readAt = Date()
    }

    private func add() {
        guard let rule = ready else { return }
        mail.addRule(rule)
        said = ""
        read = nil
    }
}

// MARK: - Follow-up reminders

extension MailModel {
    /// Notes the wish to be reminded about a mail that is about to be queued. Call before `send`.
    func planFollowUp(for out: MailOutgoing, days: Int) {
        let id = MIMEMessage.parse(out.raw).header("Message-ID") ?? ""
        store.planFollowUp(id: out.id, account: out.account, messageID: id, people: out.recipients, subject: out.subject, days: id.isEmpty ? 0 : days)
    }

    /// Drops reminders that got their answer, and tells about the ones whose day has come.
    func checkFollowUps(now: Date = Date()) {
        let dropped = store.dropAnsweredFollowUps()
        let due = store.dueFollowUps(now: now)
        if dropped > 0 || !due.isEmpty { reload() }
        if !due.isEmpty { MailNotices.noAnswer(due) }
    }

    func moveFollowUp(_ one: MailFollowUp, to date: Date) {
        store.setFollowUp(id: one.id, due: date)
        reload()
        AppModel.shared.toast("Kea reminds you " + MailFormat.when(date))
    }

    func removeFollowUp(_ one: MailFollowUp) {
        store.removeFollowUp(id: one.id)
        reload()
    }

    /// Opens a new mail to the same people, in the same conversation, to ask again.
    func writeAgain(_ one: MailFollowUp) {
        guard account(one.account) != nil else { return }
        let subject = one.subject.lowercased().hasPrefix("re:") ? one.subject : "Re: " + one.subject
        let next = MailComposer(account: one.account, to: one.people.map { MailPerson(name: "", address: $0) }, subject: subject)
        if !one.messageID.isEmpty {
            next.inReplyTo = "<" + one.messageID + ">"
            next.references = [next.inReplyTo]
        }
        next.title = "Follow-up"
        // Asked again: the old reminder is done. A new one can be set on this mail.
        next.remindDays = 3
        store.removeFollowUp(id: one.id)
        compose(next)
        reload()
    }

    static let remindChoices: [(days: Int, title: String)] = [(1, "In 1 Day"), (3, "In 3 Days"), (7, "In 1 Week"), (14, "In 2 Weeks")]

    /// The words on the Remind Me button of a mail: what is set, in full.
    static func remindWords(_ days: Int) -> String {
        guard days > 0 else { return "Remind Me" }
        return "Remind: " + (remindChoices.first { $0.days == days }?.title.replacingOccurrences(of: "In ", with: "") ?? "\(days) Days")
    }
}

/// The Follow-ups list: every reminder, the ones without an answer first.
struct MailFollowUpList: View {
    private let mail = MailModel.shared
    @State private var picking: String?
    @State private var date = Date().addingTimeInterval(86400)

    var body: some View {
        if mail.followUps.isEmpty {
            VStack(spacing: 6) {
                Text("No follow-ups").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                Text("When you write a mail, pick Remind Me. If nobody answers in time, Kea tells you and the mail shows here.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(mail.followUps) { one in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("To: " + one.people.joined(separator: ", ")).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Spacer(minLength: 6)
                                Text(one.isDue ? "No answer yet" : MailFormat.when(one.due))
                                    .font(.system(size: 12, weight: one.isDue ? .medium : .regular))
                                    .foregroundStyle(one.isDue ? Color.primary : Color.secondary)
                            }
                            Text(one.subject.isEmpty ? "(no subject)" : one.subject).font(.system(size: 13)).lineLimit(1)
                            Text("Sent " + MailFormat.when(one.sent)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            HStack(spacing: 8) {
                                Button("Write Again") { mail.writeAgain(one) }.buttonStyle(BarButtonStyle())
                                    .help("Opens a new mail to the same people, in the same conversation")
                                Menu {
                                    ForEach(MailModel.remindChoices, id: \.days) { choice in
                                        Button(choice.title) { mail.moveFollowUp(one, to: Date().addingTimeInterval(Double(choice.days) * 86400)) }
                                    }
                                    Divider()
                                    Button("Pick a Date…") { date = max(one.due, Date().addingTimeInterval(3600)); picking = one.id }
                                } label: {
                                    Text("Change Date")
                                }
                                .menuStyle(.button).buttonStyle(BarButtonStyle()).menuIndicator(.hidden).fixedSize()
                                .popover(isPresented: Binding(get: { picking == one.id }, set: { if !$0 { picking = nil } }), arrowEdge: .bottom) {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text("Remind me on").font(.system(size: 13, weight: .medium))
                                        DatePicker("", selection: $date, in: Date()..., displayedComponents: [.date, .hourAndMinute]).labelsHidden().datePickerStyle(.field)
                                        HStack {
                                            Spacer()
                                            Button("Cancel") { picking = nil }
                                            Button("Set") { picking = nil; mail.moveFollowUp(one, to: date) }.keyboardShortcut(.defaultAction)
                                        }
                                    }
                                    .padding(14)
                                    .frame(width: 260)
                                }
                                Button("Delete") { mail.removeFollowUp(one) }.buttonStyle(BarButtonStyle())
                                    .help("Stops this reminder. The mail you sent stays where it is.")
                            }
                            .padding(.top, 4)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1).padding(.leading, 16)
                    }
                }
            }
        }
    }
}

// MARK: - Saved replies

extension MailComposer {
    /// What you typed yourself: without the signature under it.
    var ownText: String {
        let signature = from?.signature ?? ""
        let own = signature.isEmpty ? text : text.replacingOccurrences(of: signature, with: "")
        return own.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Puts a saved reply under what is written so far, over the signature.
    func insert(_ reply: MailSavedReply) {
        let signature = from?.signature ?? ""
        if !signature.isEmpty, let range = text.range(of: signature, options: .backwards) {
            let before = text[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            text = (before.isEmpty ? "" : before + "\n\n") + reply.text + "\n\n" + text[range.lowerBound...]
        } else {
            let before = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = (before.isEmpty ? "" : before + "\n\n") + reply.text
        }
        changed()
    }
}

@MainActor
enum MailReplies {
    private static var mail: MailModel { MailModel.shared }

    /// Asks for a name and the text. Nil when cancelled or left empty.
    static func ask(_ old: MailSavedReply?, text: String = "") -> MailSavedReply? {
        let alert = NSAlert()
        alert.messageText = old == nil ? "New Saved Reply" : "Edit Saved Reply"
        alert.informativeText = "Give it a short name. The text goes into a mail when you pick it under Replies."
        let name = NSTextField(frame: NSRect(x: 0, y: 128, width: 340, height: 24))
        name.placeholderString = "Name, like “Thanks, got it”"
        name.stringValue = old?.name ?? ""
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 340, height: 120))
        field.string = old?.text ?? text
        field.font = .systemFont(ofSize: 13)
        field.isRichText = false
        let scroll = NSScrollView(frame: field.frame)
        scroll.documentView = field
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 152))
        box.addSubview(scroll)
        box.addSubview(name)
        alert.accessoryView = box
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = name
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let body = field.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        var title = name.stringValue.trimmingCharacters(in: .whitespaces)
        if title.isEmpty { title = String(body.split(whereSeparator: \.isNewline).first.map(String.init)?.prefix(40) ?? "Reply") }
        return MailSavedReply(id: old?.id ?? UUID().uuidString, name: String(title.prefix(60)), text: body)
    }

    static func save(_ reply: MailSavedReply) {
        if let index = mail.prefs.replies.firstIndex(where: { $0.id == reply.id }) {
            mail.prefs.replies[index] = reply
        } else {
            mail.prefs.replies.append(reply)
        }
    }

    /// Keeps what is written in the open mail as a reply to use again.
    static func keep(from composer: MailComposer) {
        guard let reply = ask(nil, text: composer.ownText) else { return }
        save(reply)
        AppModel.shared.toast("Saved “\(reply.name)”")
    }
}

/// What the Replies menu in a mail holds. Also used inside the More menu of a narrow window.
struct MailRepliesItems: View {
    let composer: MailComposer
    private let mail = MailModel.shared

    var body: some View {
        if mail.prefs.replies.isEmpty { Text("No saved replies yet") }
        ForEach(mail.prefs.replies) { reply in
            Button(reply.name) { composer.insert(reply) }
        }
        Divider()
        Button("Save This Text as a Reply…") { MailReplies.keep(from: composer) }.disabled(composer.ownText.isEmpty)
        Button("Edit Saved Replies…") { (NSApp.delegate as? AppDelegate)?.showSettings(pane: "mail") }
    }
}

/// What the Remind Me menu in a mail holds.
struct MailRemindItems: View {
    @Bindable var composer: MailComposer

    var body: some View {
        Picker("Remind me if nobody answers", selection: $composer.remindDays) {
            Text("No Reminder").tag(0)
            ForEach(MailModel.remindChoices, id: \.days) { Text($0.title).tag($0.days) }
        }
        .pickerStyle(.inline)
    }
}

/// The label of a small menu in the bar under a mail: words, then the two small arrows.
struct MailBarMenuLabel: View {
    let text: String
    var minWidth: CGFloat?

    var body: some View {
        HStack(spacing: 5) {
            Text(text).font(.system(size: 13, weight: .medium)).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 11).frame(minWidth: minWidth).frame(height: 26)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// Settings › Mail: the saved replies.
struct MailRepliesSettings: View {
    @Bindable private var mail = MailModel.shared

    var body: some View {
        Section {
            ForEach(mail.prefs.replies) { reply in
                LabeledContent {
                    HStack(spacing: 8) {
                        Button("Edit…") { if let next = MailReplies.ask(reply) { MailReplies.save(next) } }
                        Button("Remove") { mail.prefs.replies.removeAll { $0.id == reply.id } }
                    }
                } label: {
                    Text(reply.name)
                    Text(reply.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "").lineLimit(1)
                }
            }
            LabeledContent {
                Button("New Reply…") { if let next = MailReplies.ask(nil) { MailReplies.save(next) } }
            } label: {
                Text(mail.prefs.replies.isEmpty ? "None yet" : "Add one more").foregroundStyle(.secondary)
            }
        } header: {
            Text("Saved replies")
        } footer: {
            Text("Answers you send often. In a mail, pick one under Replies and it goes in over your signature.")
        }
    }
}

// MARK: - Invites and dates

@MainActor
enum MailCalendar {
    private static var mail: MailModel { MailModel.shared }

    static let answers: [(answer: String, button: String, said: String, subject: String)] = [
        ("ACCEPTED", "Accept", "You said yes", "Accepted"),
        ("TENTATIVE", "Maybe", "You said maybe", "Maybe"),
        ("DECLINED", "Decline", "You said no", "Declined"),
    ]

    /// Sends your answer to the organizer, as a mail their calendar reads. It waits out the Undo Send time like any mail.
    static func answer(_ invite: MailInvite, in message: MailRow, with answer: String) {
        guard let account = mail.account(message.account), let organizer = invite.organizer,
              let words = answers.first(where: { $0.answer == answer }) else { return }
        // Answer as the guest the invite names, when one of your addresses is on its list.
        let own = Set(mail.ownAddresses.map { $0.lowercased() })
        let guest = invite.guests.first { $0.address.lowercased() == account.address.lowercased() } ?? invite.guests.first { own.contains($0.address.lowercased()) }
        let me = MailPerson(name: account.person.name, address: guest?.address ?? account.address)
        let title = invite.title.isEmpty ? "Invite" : invite.title
        let verb = ["ACCEPTED": "accepted", "TENTATIVE": "may come to", "DECLINED": "declined"][answer] ?? "answered"
        var draft = MIMEDraft(from: MailDraftCodec.address(account.person), to: [MailDraftCodec.address(organizer)],
                              subject: words.subject + ": " + title,
                              text: "\(me.name.isEmpty ? me.address : me.name) \(verb) “\(title)”.",
                              inReplyTo: message.messageID.isEmpty ? nil : message.messageID,
                              references: message.references + (message.messageID.isEmpty ? [] : [message.messageID]))
        draft.invite = MailInviteReader.reply(to: invite, as: me, answer: answer)
        draft.inviteMethod = "REPLY"
        draft.stampMessageID()
        let out = MailOutgoing(id: "invite-" + UUID().uuidString, account: account.id, sender: account.address, recipients: draft.recipients,
                               subject: draft.subject, raw: draft.data(), sendAt: Date().addingTimeInterval(Double(mail.prefs.undoSeconds)),
                               answering: message.id, origin: message.account)
        mail.store.setInviteAnswer(uid: invite.uid, answer: answer, out: out.id)
        mail.inviteStamp += 1
        mail.send(out, later: false, keepingComposer: true)
    }

    /// Hands the invite to the Mac's Calendar, which asks before it adds anything.
    static func add(_ invite: MailInvite) {
        open(invite.source, name: invite.title.isEmpty ? "Invite" : invite.title)
    }

    /// Makes an event from a date found in a mail and hands it to Calendar.
    static func add(_ date: MailFoundDate, from message: MailRow) {
        let text = MailInviteReader.event(title: message.subject.isEmpty ? "From a mail" : message.subject, start: date.date, hasTime: date.hasTime,
                                          note: "From a mail by \(message.from.shown): “\(date.words)”")
        open(text, name: message.subject.isEmpty ? "Event" : message.subject)
    }

    private static func open(_ text: String, name: String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Kea Events", isDirectory: true)
        // Yesterday's files are cleared out first.
        try? FileManager.default.removeItem(at: folder)
        let safe = name.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }.map(String.init).joined().prefix(60)
        let file = folder.appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent((safe.isEmpty ? "Event" : String(safe)) + ".ics")
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file, options: .atomic)
        } catch {
            AppModel.shared.toast("The event could not be made ready for Calendar")
            return
        }
        #if DEBUG
        DebugState.mailNotes.append("calendar | " + file.path)
        if ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1" { return }
        #endif
        if !NSWorkspace.shared.open(file) { AppModel.shared.toast("Calendar did not open the event") }
    }
}

/// The card over a mail that carries a meeting invite.
struct MailInviteCard: View {
    let invite: MailInvite
    let message: MailRow
    private let mail = MailModel.shared

    var body: some View {
        let _ = mail.inviteStamp
        let given = invite.uid.isEmpty ? "" : mail.store.inviteAnswer(uid: invite.uid)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: invite.isCancelled ? "calendar.badge.minus" : "calendar").font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(invite.title.isEmpty ? "Invite" : invite.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    let when = invite.when()
                    if !when.isEmpty { Text(when + (invite.repeats ? " · repeats" : "")).font(.system(size: 13)) }
                    if !invite.place.isEmpty { Text(invite.place).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled) }
                    if let organizer = invite.organizer {
                        Text("From " + organizer.shown + (invite.guests.count > 1 ? " · \(invite.guests.count) invited" : ""))
                            .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            if invite.isCancelled {
                Text("This event was called off.").font(.system(size: 13)).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    if invite.wantsAnswer, !message.mine {
                        ForEach(MailCalendar.answers, id: \.answer) { choice in
                            Button(choice.button) { MailCalendar.answer(invite, in: message, with: choice.answer) }
                                .buttonStyle(BarButtonStyle(main: given.isEmpty && choice.answer == "ACCEPTED"))
                                .disabled(given == choice.answer)
                        }
                    }
                    Button("Add to Calendar") { MailCalendar.add(invite) }.buttonStyle(BarButtonStyle())
                        .help("Opens it in Calendar, which asks before it adds anything")
                    Spacer(minLength: 0)
                }
                if let said = MailCalendar.answers.first(where: { $0.answer == given })?.said, let organizer = invite.organizer {
                    Text(said + ". Your answer went to " + organizer.shown + ".").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .mailBox(radius: 12, lift: 1.3)
    }
}

/// A day the mail speaks of, to put in the calendar.
struct MailDateCard: View {
    let date: MailFoundDate
    let message: MailRow

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "calendar.badge.plus").font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(date.shown()).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text("“\(date.words)” in this mail").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Add to Calendar") { MailCalendar.add(date, from: message) }.buttonStyle(BarButtonStyle(small: true)).fixedSize()
                .help("Opens it in Calendar, which asks before it adds anything")
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
        .mailBox(radius: 10, lift: 1.3)
    }
}

// MARK: - Morning brief

extension MailModel {
    /// Every 20 seconds: reminders that got an answer or came due, and the morning card.
    func extrasTick(_ now: Date) {
        extraBeat += 1
        guard extraBeat % 20 == 1 else { return }
        checkFollowUps(now: now)
        refreshBrief(now: now)
    }

    /// The card shows from five in the morning until noon, or until you close it.
    func refreshBrief(now: Date = Date(), force: Bool = false) {
        guard force || (prefs.morningBrief && !accounts.isEmpty && MailBriefMaker.isMorning(now) && prefs.briefDay != MailBriefMaker.day(now)) else {
            if brief != nil { brief = nil }
            return
        }
        let calendar = Calendar.current
        let night = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86400)
        let made = MailBriefMaker.make(new: store.unreadSince(MailBriefMaker.since(now)), asks: store.threads(.needsReply, limit: 10).map(\.latest),
                                       followUpsDue: store.followUpsDue(), wakingToday: store.snoozesEnding(from: now, to: night), now: now)
        let next = made.isEmpty ? nil : made
        if brief != next { brief = next }
    }

    func closeBrief() {
        prefs.briefDay = MailBriefMaker.day(Date())
        brief = nil
    }
}

/// The morning card over the inbox.
struct MailBriefCard: View {
    let brief: MailBrief
    private let mail = MailModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(brief.greeting).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Button("Done") { mail.closeBrief() }.buttonStyle(BarButtonStyle(small: true)).fixedSize()
                    .help("Closes the card until tomorrow morning")
            }
            if !brief.counts.isEmpty { Text(brief.counts).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true) }
            if !brief.asks.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Waiting for your answer").font(.system(size: 12)).foregroundStyle(.secondary)
                    ForEach(brief.asks) { row in
                        Button { mail.show(row.id) } label: {
                            HStack(spacing: 6) {
                                Text(row.from.shown).font(.system(size: 13, weight: .medium)).lineLimit(1).layoutPriority(1)
                                Text(row.subject.isEmpty ? "(no subject)" : row.subject).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .frame(height: 22)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !brief.also.isEmpty {
                Button { mail.place = .followUps } label: {
                    Text(brief.also).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .mailBox(radius: 12, lift: 1.3)
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
}
