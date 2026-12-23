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
    /// "From Northwind · Last month · About “invoice”", or what was typed for an ordinary search.
    var said: String
    var count = 0
    /// Said when the reading found nothing and the plain words did.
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

    // MARK: Search in plain words

    /// Reads what is typed in the search field: a sender, a time, a sort of mail, and what it is about. When that
    /// reading finds nothing and the bare words do, the bare words win, and the line says so.
    func readSearch() {
        let typed = searchText.trimmingCharacters(in: .whitespaces)
        var plan: MailFindPlan?
        var byModel = false
        if let helped = modelFind, helped.typed == typed {
            plan = helped.plan
            byModel = true
        } else {
            modelFind = nil
            if let read = MailFind.read(typed), read.hasShape { plan = read }
        }
        var note = ""
        if let read = plan, !byModel, store.count(.find(read)) == 0, store.count(.search(typed)) > 0 {
            note = "Nothing fits \(Self.said(read)). Showing mail with these words instead."
            plan = nil
        }
        findPlan = plan
        let busy = found?.busy ?? false
        found = MailFound(said: plan.map(Self.said) ?? "Mail with “\(typed)”", count: found?.count ?? 0, note: note, byModel: byModel, busy: busy)
    }

    static func said(_ plan: MailFindPlan) -> String {
        plan.said(kindName: { MailPlace.kind($0).title }).joined(separator: " · ")
    }

    /// Return in the search field, when this Mac's own reading found nothing: a model on this Mac reads the words
    /// again. It is given the typed words only, never mail.
    func findWithModel() {
        let typed = searchText.trimmingCharacters(in: .whitespaces)
        guard place == .search, threads.isEmpty, typed.split(separator: " ").count >= 3, modelFind?.typed != typed, found?.busy != true else { return }
        guard let pick = AIHub.shared.pick(job: .sort, length: typed.count, outsideAllowed: false), !pick.outside else { return }
        found?.busy = true
        Task { [weak self] in
            let answer = try? await AIHub.shared.run(pick, system: MailFind.instructions(), prompt: typed)
            guard let self else { return }
            self.found?.busy = false
            guard let answer, let plan = MailFind.plan(fromModel: answer, typed: typed), self.searchText.trimmingCharacters(in: .whitespaces) == typed else { return }
            self.modelFind = (typed, plan)
            self.reload()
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
                if found.busy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
                        Text("Reading it again…").font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else {
                    Text(found.said).font(.system(size: 13)).foregroundStyle(.primary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .help(found.byModel ? "The model on this Mac read your words this way. It saw the words only, no mail." : "How Kea read what you typed")
                    HStack(spacing: 8) {
                        Text(found.count == 1 ? "1 conversation" : "\(found.count) conversations")
                            .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        Spacer(minLength: 4)
                        if found.count > 1 {
                            Button("Select All \(found.count)") { mail.selectAll() }
                                .buttonStyle(BarButtonStyle(small: true)).fixedSize()
                        }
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
