import AppKit
import KeaCore
import SwiftUI

/// The last thing done to conversations, while it can still be taken back.
struct MailDone {
    var words: String
    var until: Date
    var undo: @MainActor () -> Void
    /// A move waits for Undo's time to run out. Until then the mail is only hidden, and this is what moves it.
    var commit: (@MainActor () -> Void)?
}

/// How a search was read, for the line over its results.
struct MailFound: Equatable {
    /// "From Northwind · Last month · About “invoice”", or what was typed while no model has read it.
    var said: String
    var count = 0
    /// Said when not everything asked for could be found, and what is shown in its place.
    var note = ""
    /// A model read the words.
    var byModel = false
    /// A model is reading the words now.
    var busy = false
}

// MARK: - Picking several conversations

extension MailModel {
    var selectedRows: [MailThreadRow] { threads.filter { selection.contains($0.id) } }

    /// The conversations a button or a key is about: the picked ones, else the open one.
    var actingRows: [MailThreadRow] {
        if !selection.isEmpty { return selectedRows }
        return composer == nil ? (openThread.map { [$0] } ?? []) : []
    }

    /// A click on a row: plain opens it, ⌘ adds or takes one, ⇧ takes the run from the last one.
    func click(_ row: MailThreadRow, flags: NSEvent.ModifierFlags) {
        if flags.contains(.command) {
            var now = selection
            // The open conversation is part of what you are picking.
            if now.isEmpty, let openID, openID != row.id, composer == nil, threads.contains(where: { $0.id == openID }) { now.insert(openID) }
            if now.contains(row.id) { now.remove(row.id) } else { now.insert(row.id) }
            selection = now
            anchorID = row.id
            cursorID = row.id
        } else if flags.contains(.shift), let from = anchorID ?? openID, from != row.id {
            selectRun(from: from, to: row.id)
        } else {
            selection = []
            anchorID = row.id
            cursorID = row.id
            composer = nil
            openID = row.id
        }
    }

    private func selectRun(from: String, to: String) {
        guard let a = threads.firstIndex(where: { $0.id == from }), let b = threads.firstIndex(where: { $0.id == to }) else { return }
        selection = Set(threads[min(a, b)...max(a, b)].map(\.id))
        anchorID = from
        cursorID = to
    }

    /// ⇧↓ and ⇧↑: the run grows or shrinks by one row.
    func extendSelection(_ offset: Int) {
        guard !threads.isEmpty else { return }
        let from = anchorID ?? openID ?? threads[0].id
        let at = threads.firstIndex { $0.id == (cursorID ?? openID ?? from) } ?? 0
        let next = min(max(at + offset, 0), threads.count - 1)
        selectRun(from: from, to: threads[next].id)
    }

    func selectAll() {
        guard !threads.isEmpty else { return }
        selection = Set(threads.map(\.id))
        anchorID = threads.first?.id
        cursorID = threads.last?.id
    }

    func clearSelection() {
        selection = []
    }

    // MARK: Doing something to many, with one Undo

    /// Notes what was just done, with the way back. A move that was waiting for the Undo before it happens now.
    func did(_ words: String, undo: @escaping @MainActor () -> Void, commit: (@MainActor () -> Void)? = nil) {
        settleDone()
        let seconds = Double(max(5, prefs.undoSeconds))
        done = MailDone(words: words, until: Date().addingTimeInterval(seconds), undo: undo, commit: commit)
        doneTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.settleDone()
        }
    }

    /// Undo's time is over (or Kea quits, or the next thing was done): what was held back really moves.
    func settleDone() {
        doneTask?.cancel()
        doneTask = nil
        guard let last = done else { return }
        done = nil
        last.commit?()
    }

    func undoDone() {
        doneTask?.cancel()
        doneTask = nil
        guard let last = done else { return }
        done = nil
        last.undo()
    }

    var doneSecondsLeft: Int { max(0, Int((done?.until.timeIntervalSinceNow ?? 0).rounded(.up))) }

    /// Moves conversations to Archive, Trash or the inbox. They leave every list at once, but the move itself
    /// waits a few seconds: one Undo brings all of them back, and nothing was told to the server yet.
    func file(_ rows: [MailThreadRow], to role: String) {
        guard !rows.isEmpty else { return }
        settleDone()
        var usable: [MailThreadRow] = []
        var lacking: String?
        for row in rows {
            let account = row.latest.account
            if store.mailbox(account: account, role: role) ?? (role == "archive" ? store.mailbox(account: account, role: "all") : nil) != nil {
                usable.append(row)
            } else {
                lacking = account
            }
        }
        if let lacking { AppModel.shared.toast("\(account(lacking)?.name ?? "This account") has no \(role == "archive" ? "Archive" : role.capitalized) folder.") }
        guard !usable.isEmpty else { return }
        let from: Set<String> = role == "archive" ? ["inbox"] : (role == "inbox" ? ["archive", "trash", "junk", ""] : ["inbox", "archive", "all", "sent", "drafts", "junk", ""])
        let keys = usable.map { (account: $0.latest.account, thread: $0.latest.thread) }
        let ids = Set(usable.map(\.id))
        let wasOpen = openID
        if let openID, ids.contains(openID) {
            // After one conversation the next one opens, as before. After many, none does.
            var next: String?
            if usable.count == 1, let index = threads.firstIndex(where: { $0.id == openID }) {
                next = threads[(index + 1)...].first { !ids.contains($0.id) }?.id ?? threads[..<index].last { !ids.contains($0.id) }?.id
            }
            self.openID = next
        }
        selection = []
        store.hold(keys)
        reload()
        let count = usable.count
        let words: String = switch role {
        case "archive": count == 1 ? "Archived" : "\(count) conversations archived"
        case "trash": count == 1 ? "Moved to Trash" : "\(count) conversations moved to Trash"
        default: count == 1 ? "Moved to the inbox" : "\(count) conversations moved to the inbox"
        }
        did(words, undo: { [weak self] in
            guard let self else { return }
            self.store.release(keys)
            self.reload()
            if count == 1 { if wasOpen == usable[0].id { self.openID = wasOpen } } else { self.selection = ids.intersection(Set(self.threads.map(\.id))) }
        }, commit: { [weak self] in
            guard let self else { return }
            self.store.release(keys)
            var touched = Set<String>()
            for row in usable where self.move(account: row.latest.account, thread: row.latest.thread, to: role, from: from) { touched.insert(row.latest.account) }
            for account in touched where !self.keepsFoldersHere(account) { self.push(account) }
            self.reload()
        })
    }

    /// Trash for what is picked. Deleting many asks first, with the count.
    func trash(_ rows: [MailThreadRow]) {
        guard rows.count > 1 else {
            if let only = rows.first { trash(only) }
            return
        }
        let inTrash = rows.filter { $0.latest.role == "trash" }
        let alert = NSAlert()
        if inTrash.count == rows.count {
            alert.messageText = "Delete \(rows.count) conversations for good?"
            alert.informativeText = "This cannot be undone."
            alert.addButton(withTitle: "Delete \(rows.count)")
        } else {
            alert.messageText = "Move \(rows.count) conversations to Trash?"
            alert.informativeText = "You can bring them back with Undo, or later from Trash."
            alert.addButton(withTitle: "Move to Trash")
        }
        alert.addButton(withTitle: "Cancel")
        // The action is the main button (Return), Cancel is beside it (Esc), as the Finder does for Empty Trash.
        // Kea never marks it destructive: macOS then draws red words on a red fill, which is hard to read.
        #if DEBUG
        let yes = DebugState.mailSkipAsk || alert.runModal() == .alertFirstButtonReturn
        #else
        let yes = alert.runModal() == .alertFirstButtonReturn
        #endif
        guard yes else { return }
        if inTrash.count == rows.count {
            settleDone()
            if let openID, selection.contains(openID) { self.openID = nil }
            selection = []
            deleteForGood(rows)
            reload()
            AppModel.shared.toast("\(rows.count) conversations deleted")
        } else {
            file(rows.filter { $0.latest.role != "trash" }, to: "trash")
        }
    }

    func setRead(_ read: Bool, rows: [MailThreadRow]) {
        let changing = rows.flatMap { mails(of: $0) }.filter { !$0.mine && $0.seen != read }
        guard !changing.isEmpty else { return }
        setRead(read, mails: changing)
        guard rows.count > 1 else { return }
        // To take it back, the same mails get their old mark again.
        let back = changing.map { mail -> MailRow in var mail = mail; mail.seen = read; return mail }
        did("\(rows.count) conversations marked as \(read ? "read" : "unread")", undo: { [weak self] in self?.setRead(!read, mails: back) })
    }

    func setFlag(_ on: Bool, rows: [MailThreadRow]) {
        for row in rows where row.flagged != on { toggleFlag(row) }
    }

    /// Hides conversations until a time, or brings them back with nil.
    func snooze(_ rows: [MailThreadRow], until: Date?) {
        guard !rows.isEmpty else { return }
        settleDone()
        let ids = Set(rows.map(\.id))
        let next = until != nil && rows.count == 1 ? neighbour(of: rows[0].id) : nil
        for row in rows { store.snooze(thread: row.latest.thread, account: row.latest.account, until: until) }
        if until != nil, let openID, ids.contains(openID) { self.openID = next }
        selection = []
        reload()
        guard let until else { return }
        if rows.count == 1 {
            AppModel.shared.toast("Snoozed until " + MailFormat.when(until))
        } else {
            did("\(rows.count) conversations snoozed until " + MailFormat.when(until), undo: { [weak self] in
                guard let self else { return }
                for row in rows { self.store.snooze(thread: row.latest.thread, account: row.latest.account, until: row.snoozedUntil) }
                self.reload()
                self.selection = ids.intersection(Set(self.threads.map(\.id)))
            })
        }
    }

    // MARK: Search

    /// The list for what is typed in the search field.
    ///
    /// While you type, the words are looked for as they are: every one must be there, in any of its forms. When no
    /// mail holds them all, the commonest words in your own mail are left out until some mail fits. Once a model
    /// has read the words (`readWithModel`), its reading is used: who, when, which marks, about what, and other
    /// ways to say it. Kea has no word list of its own in any of this.
    func searchRows() -> [MailThreadRow] {
        let typed = searchText.trimmingCharacters(in: .whitespaces)
        var rows: [MailThreadRow] = []
        var close: Set<String> = []
        var note = ""
        var said = "Mail with “\(typed)”"
        var plan = findReads[typed] ?? nil
        var unfit = ""
        // The model named other ways to say it and kept none of the typed words to hold on to ("show my payslips"
        // came back as "salary"). The typed words are looked for as they are, and its words only add what is close.
        var others: MailFindPlan?
        if let read = plan, read.words.isEmpty, !read.hasShape {
            others = read
            plan = nil
        }
        if let read = plan {
            rows = store.threads(.find(read), limit: 400)
            if !read.also.isEmpty {
                let have = Set(rows.map(\.id))
                let more = store.threads(.findClose(read), limit: 200).filter { !have.contains($0.id) }
                close = Set(more.map(\.id))
                rows += more
            }
            if rows.isEmpty {
                // The reading fits no mail: the words as typed get their turn, and the line says so.
                var bare = read
                bare.also = []
                unfit = Self.said(bare)
                plan = nil
            } else {
                said = Self.said(read)
            }
        }
        if plan == nil {
            rows = store.threads(.search(typed), limit: 400)
            if rows.isEmpty, let less = store.relaxed(typed) {
                rows = store.threads(.search(less.search), limit: 400)
                let kept = MailStore.searchWords(less.search).map { "“\($0)”" }.joined(separator: " ")
                // With the model's other words on the same line, the words that were kept say it all.
                if others != nil { said = "Mail with \(kept)" } else if !unfit.isEmpty {
                    note = "Nothing fits \(unfit). Showing mail with \(kept)."
                } else {
                    note = (less.left.count == 1 ? "No mail has “\(less.left[0])” too." : "No mail has all of these words.") + " Showing mail with \(kept)."
                }
            } else if !unfit.isEmpty, !rows.isEmpty {
                note = "Nothing fits \(unfit). Showing mail with these words instead."
            }
        }
        if let others {
            let have = Set(rows.map(\.id))
            let more = store.threads(.findClose(others), limit: 200).filter { !have.contains($0.id) }
            if !more.isEmpty {
                close = Set(more.map(\.id))
                rows += more
                said += " · Also " + others.also.map { "“\($0)”" }.joined(separator: ", ")
            }
        }
        findPlan = plan
        closeIDs = close
        found = MailFound(said: said, count: rows.count, note: note, byModel: plan != nil || !close.isEmpty, busy: findReading != nil)
        return rows
    }

    /// What Kea calls each sort of mail in its sidebar, lower case: a search asks for a sort by that name.
    static var kindTitles: [String: String] {
        Dictionary(uniqueKeysWithValues: MailSortCheck.kinds.map { ($0.rawValue, MailPlace.kind($0.rawValue).title.lowercased()) })
    }

    /// How long a model may take to read a search. After that the words as typed stand.
    nonisolated static let findPatience = 12.0

    /// One question about typed words to a model: how to read them, or with `also`, other ways to say them.
    /// Apple's model is handed the shape of the answer; any other writes it out. Nil when it gave no answer in
    /// time: a slow model must not hold up the next search.
    static func ask(_ pick: AIPick, _ typed: String, also: Bool = false) async -> String? {
        #if DEBUG
        // With a stand-in for one of the two questions, the other is not sent to the real model either.
        if DebugState.mailFindAnswer != nil || DebugState.mailAlsoAnswer != nil {
            let canned = (also ? DebugState.mailAlsoAnswer : DebugState.mailFindAnswer) ?? ""
            return canned.isEmpty ? nil : canned
        }
        #endif
        return await inTime {
            if also {
                return pick.isApple ? try? await OnDeviceModel.alsoWords(typed, instructions: MailFind.alsoInstructions)
                                    : try? await AIHub.shared.run(pick, system: MailFind.alsoInstructions, prompt: typed)
            }
            return pick.isApple ? try? await OnDeviceModel.findMail(typed, instructions: MailFind.instructions())
                                : try? await AIHub.shared.run(pick, system: MailFind.instructions(), prompt: typed)
        }
    }

    /// Waits for one short answer of a model, but no longer than `patience` seconds. Nil when it took longer or gave
    /// nothing: whoever asked goes on without it.
    static func inTime(_ patience: Double = findPatience, _ question: @escaping @MainActor () async -> String?) async -> String? {
        await withCheckedContinuation { (done: CheckedContinuation<String?, Never>) in
            var answered = false
            let work = Task {
                let answer = await question()
                if !answered { answered = true; done.resume(returning: answer) }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(patience * 1_000_000_000))
                work.cancel()
                if !answered { answered = true; done.resume(returning: nil) }
            }
        }
    }

    /// The model that reads what you typed: a search, a question, a message to Mail's helper. Only one on this
    /// Mac: what you type stays here. Nil when this Mac has none ready.
    static func readerOnThisMac(for length: Int) -> AIPick? {
        guard let pick = AIHub.shared.pick(job: .sort, length: length, outsideAllowed: false), !pick.outside else { return nil }
        return pick
    }

    static func said(_ plan: MailFindPlan) -> String {
        if !plan.hasShape, plan.also.isEmpty { return "Mail with “\(plan.words.joined(separator: " "))”" }
        return plan.said(kindName: { MailPlace.kind($0).title }).joined(separator: " · ")
    }

    /// A model reads what the typed words ask for. It is given the typed words only, never mail, and only a model
    /// on this Mac is asked: what you search for stays here. Called when the typing stops, and on Return.
    func readWithModel() {
        let typed = searchText.trimmingCharacters(in: .whitespaces)
        // The search's own short forms ("from:", "is:unread") say exactly what is wanted. Nothing to read there.
        guard place == .search, typed.count >= 3, findReads[typed] == nil, findReading == nil, !MailStore.usesShortForms(typed) else { return }
        guard let pick = Self.readerOnThisMac(for: typed.count) else { return }
        findReading = typed
        found?.busy = true
        Task { [weak self] in
            // 1. Who, when and what. One word has nothing to take apart.
            var plan: MailFindPlan?
            if typed.split(separator: " ").count >= 2, let answer = await Self.ask(pick, typed), let self {
                plan = MailFind.plan(fromModel: answer, typed: typed, kindTitles: Self.kindTitles, isName: self.store.isName)
            }
            guard let self else { return }
            // Kept also when it is nothing, so the same words are not sent again.
            if self.findReads.count > 80 { self.findReads.removeAll() }
            self.findReads[typed] = .some(plan)
            var current: Bool { self.place == .search && self.searchText.trimmingCharacters(in: .whitespaces) == typed }
            // 2. Other ways to say what it is about, for the mail that is close in meaning. The reading shows first.
            if current, let topic = MailFind.alsoTopic(plan, typed: typed, isName: self.store.isName) {
                if plan != nil { self.reload() }
                if let answer = await Self.ask(pick, topic, also: true) {
                    let also = self.store.telling(MailFind.also(fromModel: answer, topic: topic))
                    var read = plan ?? MailFindPlan()
                    for phrase in also where !read.also.contains(phrase) && !read.words.contains(phrase) && read.also.count < 6 { read.also.append(phrase) }
                    if !read.isEmpty { self.findReads[typed] = .some(read) }
                }
            } else if !current {
                // You typed on before the second question was asked: these words are read in full when they come back.
                self.findReads[typed] = nil
            }
            self.findReading = nil
            self.found?.busy = false
            guard self.place == .search else { return }
            if current { self.reload() } else { self.readWithModel() }
        }
    }
}

// MARK: - Views

/// Over the list while conversations are picked: how many, and what can be done with all of them.
struct MailSelectionBar: View {
    private let mail = MailModel.shared

    var body: some View {
        let rows = mail.selectedRows
        let unread = rows.contains { $0.unread > 0 }
        let inInbox = rows.allSatisfy { $0.latest.role == "inbox" }
        HStack(spacing: 2) {
            // Short: the buttons need the room, and the pane beside the list says it in full.
            Text("\(rows.count) selected")
                .font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(.primary).lineLimit(1).fixedSize()
                .padding(.trailing, 4)
                .accessibilityLabel(rows.count == 1 ? "1 conversation selected" : "\(rows.count) conversations selected")
            Spacer(minLength: 4)
            button(unread ? "envelope.open.fill" : "envelope.badge.fill", unread ? "Mark as Read" : "Mark as Unread") { mail.setRead(unread, rows: rows) }
            if inInbox {
                button("archivebox.fill", "Archive") { mail.file(rows, to: "archive") }
            } else if rows.allSatisfy({ ["archive", "all", "trash", "junk"].contains($0.latest.role) }) {
                button("tray.and.arrow.down.fill", "Move to the Inbox") { mail.file(rows, to: "inbox") }
            }
            Menu {
                if rows.contains(where: { $0.snoozedUntil != nil }) { Button("Bring Back Now") { mail.snooze(rows, until: nil) } }
                ForEach(MailSnooze.choices(), id: \.title) { choice in
                    Button(choice.title + "    " + choice.note) { mail.snooze(rows, until: choice.date) }
                }
            } label: { symbol("moon.fill") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Snooze").accessibilityLabel("Snooze")
            if inInbox, rows.allSatisfy({ !$0.latest.mine }) {
                Menu {
                    Section("Move to Group") {
                        ForEach(MailModel.sortKinds, id: \.self) { kind in
                            Button(MailPlace.kind(kind).title) { mail.sort(rows, as: kind); mail.clearSelection() }
                        }
                    }
                } label: { symbol("folder.fill") }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help("Move to…").accessibilityLabel("Move to")
            }
            button("trash.fill", rows.allSatisfy { $0.latest.role == "trash" } ? "Delete for Good…" : "Move to Trash") { mail.trash(rows) }
            Button("Done") { mail.clearSelection() }
                .buttonStyle(BarButtonStyle(small: true)).fixedSize()
                .padding(.leading, 8)
                .help("Stop selecting (Esc)")
        }
        .padding(.leading, 16).padding(.trailing, 12)
        .frame(height: 38)
        .background(Color.accentColor.opacity(0.10))
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).frame(width: 28, height: 26).contentShape(Rectangle())
    }

    private func button(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(IconButtonStyle(tint: .secondary, size: 28, iconSize: 12))
            .help(help)
            .accessibilityLabel(help)
    }
}

/// Over a search's results: how Kea read what was typed, how much it found, and one click to pick all of it.
struct MailFoundLine: View {
    private let mail = MailModel.shared

    var body: some View {
        if let found = mail.found, mail.selection.isEmpty {
            // The reading gets a line of its own: it is the part worth reading, and it can be long.
            VStack(alignment: .leading, spacing: 2) {
                // The list is there at once, from the words as typed. A model's reading comes a moment later and
                // takes its place, so the line only says that it is on its way: nothing is taken off the screen for it.
                Text(found.said).font(.system(size: 13)).foregroundStyle(.primary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .help(found.byModel ? "The model on this Mac read your words this way. It saw the words only, no mail." : "The words as you typed them")
                HStack(spacing: 6) {
                    Text(found.count == 1 ? "1 conversation" : "\(found.count) conversations")
                        .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    if found.busy {
                        ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 12, height: 12)
                        Text("Reading your words…").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if found.count > 1 {
                        Button("Select All \(found.count)") { mail.selectAll() }
                            .buttonStyle(BarButtonStyle(small: true)).fixedSize()
                    }
                }
                if !found.note.isEmpty {
                    Text(found.note).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

/// "12 conversations archived · Undo · 6 s": the move has not happened yet, and one click brings them all back.
struct MailDoneBar: View {
    private let mail = MailModel.shared

    var body: some View {
        if let done = mail.done {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                HStack(spacing: 12) {
                    Text(done.words).font(.system(size: 13, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                    Button("Undo") { mail.undoDone() }
                        .buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 0.55, green: 0.76, blue: 1))
                        .help("Take it back (⌘Z)")
                    Text("\(mail.doneSecondsLeft) s").font(.system(size: 12)).monospacedDigit().foregroundStyle(.white.opacity(0.7))
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// The right-click menu when several conversations are picked: everything in it is about all of them.
struct MailBatchMenu: View {
    let rows: [MailThreadRow]
    private let mail = MailModel.shared

    var body: some View {
        let unread = rows.contains { $0.unread > 0 }
        let flagged = rows.allSatisfy(\.flagged)
        Button(unread ? "Mark \(rows.count) as Read" : "Mark \(rows.count) as Unread") { mail.setRead(unread, rows: rows) }
        Button(flagged ? "Remove the Flags" : "Flag \(rows.count)") { mail.setFlag(!flagged, rows: rows) }
        Menu("Snooze \(rows.count)") {
            if rows.contains(where: { $0.snoozedUntil != nil }) { Button("Bring Back Now") { mail.snooze(rows, until: nil) } }
            ForEach(MailSnooze.choices(), id: \.title) { choice in
                Button(choice.title + "    " + choice.note) { mail.snooze(rows, until: choice.date) }
            }
        }
        Divider()
        if rows.allSatisfy({ $0.latest.role == "inbox" }) {
            Button("Archive \(rows.count)") { mail.file(rows, to: "archive") }
        } else if rows.allSatisfy({ ["archive", "all", "trash", "junk"].contains($0.latest.role) }) {
            Button("Move \(rows.count) to the Inbox") { mail.file(rows, to: "inbox") }
        }
        Button(rows.allSatisfy { $0.latest.role == "trash" } ? "Delete \(rows.count) for Good…" : "Move \(rows.count) to Trash…") { mail.trash(rows) }
        Divider()
        MailSortMenu(rows: rows)
        Divider()
        Button("Deselect All") { mail.clearSelection() }
    }
}
