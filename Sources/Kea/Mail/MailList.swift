import AppKit
import KeaCore
import SwiftUI

/// The list of conversations: who, when, what about, and one line of what it says.
struct MailList: View {
    @Environment(\.theme) private var theme
    private let mail = MailModel.shared
    @FocusState private var focused: Bool

    private struct Group: Identifiable {
        let id: String
        var title: String
        /// The account a group stands for, when the list is cut up by account.
        var account: MailAccount?
        var rows: [MailThreadRow]
    }

    /// The list goes by day, newest first. A list that holds several accounts can go by account instead.
    private var groups: [Group] {
        var out: [Group] = []
        var index: [String: Int] = [:]
        func add(_ id: String, _ title: String, _ account: MailAccount?, _ row: MailThreadRow) {
            if let i = index[id] { out[i].rows.append(row) } else { index[id] = out.count; out.append(Group(id: id, title: title, account: account, rows: [row])) }
        }
        if mail.groupsByAccount {
            // Accounts keep the order they have in the sidebar.
            for account in mail.accounts {
                for row in mail.threads where row.latest.account == account.id { add(account.id, account.name, account, row) }
            }
            return out
        }
        let now = Date()
        // In a search, mail that says it another way comes after the mail with the words themselves.
        let close = mail.place == .search ? mail.closeIDs : []
        for row in mail.threads where !close.contains(row.id) {
            let day = MailFormat.group(row.latest.date, now: now)
            add(day, day, nil, row)
        }
        for row in mail.threads where close.contains(row.id) { add("close", "Close in Meaning", nil, row) }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            if case .inbox = mail.place, mail.screenerCount > 0 {
                // The whole row opens the list; Review is the button you see and the one the keyboard reaches.
                HStack(spacing: 8) {
                    Image(systemName: "person.fill.questionmark").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    Text(mail.screenerCount == 1 ? "1 new sender is waiting for a yes or no" : "\(mail.screenerCount) new senders are waiting for a yes or no")
                        .font(.system(size: 13)).foregroundStyle(.primary).lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Review") { mail.place = .screener }.buttonStyle(BarButtonStyle(small: true)).fixedSize()
                }
                .padding(.horizontal, 16)
                .frame(height: 38)
                .contentShape(Rectangle())
                .onTapGesture { mail.place = .screener }
                .help("People who never wrote to you before. Say yes to keep their mail, no to keep it out of the inbox.")
                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1)
            }
            if mail.place == .screener || mail.place == .screenedOut {
                HStack(spacing: 6) {
                    Button { mail.place = .inbox(nil) } label: {
                        HStack(spacing: 4) { Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold)); Text("Inbox") }
                    }
                    .buttonStyle(BarButtonStyle(small: true)).fixedSize()
                    Spacer()
                    Button(mail.place == .screener ? "Screened Out" : "New Senders") { mail.place = mail.place == .screener ? .screenedOut : .screener }
                        .buttonStyle(BarButtonStyle(small: true)).fixedSize()
                }
                .padding(.horizontal, 16)
                .frame(height: 38)
                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1)
            }

            // A filter that is on is said in words: a list that looks the same with it must not look broken.
            if mail.filter != .all, mail.place != .sendLater, mail.place != .followUps {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    Text(mail.filter.words).font(.system(size: 13)).foregroundStyle(.primary).lineLimit(1)
                    Text("\(mail.threads.count) of \(mail.unfiltered)").font(.system(size: 13)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Show All") { mail.filter = .all }
                        .buttonStyle(BarButtonStyle(small: true)).fixedSize()
                }
                .padding(.horizontal, 16)
                .frame(height: 38)
                .accessibilityElement(children: .combine)
                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1)
            }

            // Mail that is left out is said in words, with a way to see it.
            if mail.place == .role("sent"), mail.unsubscribes > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "envelope.badge.shield.half.filled.fill").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    Text(mail.showsUnsubscribes ? "Showing \(mail.unsubscribes) unsubscribe \(mail.unsubscribes == 1 ? "mail" : "mails")"
                                                : "\(mail.unsubscribes) unsubscribe \(mail.unsubscribes == 1 ? "mail" : "mails") left out")
                        .font(.system(size: 13)).foregroundStyle(.primary).lineLimit(1)
                        .help("Mail your mail service sent for you when you pressed Unsubscribe.")
                    Spacer(minLength: 4)
                    Button(mail.showsUnsubscribes ? "Hide" : "Show") { mail.showsUnsubscribes.toggle() }
                        .buttonStyle(BarButtonStyle(small: true)).fixedSize()
                }
                .padding(.horizontal, 16)
                .frame(height: 38)
                .accessibilityElement(children: .combine)
                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1)
            }

            if !mail.selection.isEmpty {
                MailSelectionBar()
                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1)
            } else if mail.place == .search, mail.found != nil {
                MailFoundLine()
                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1)
            }

            if case .inbox = mail.place, let brief = mail.brief, mail.selection.isEmpty {
                MailBriefCard(brief: brief)
            }

            if mail.place == .sendLater {
                MailOutboxList()
            } else if mail.place == .followUps {
                MailFollowUpList()
            } else if mail.threads.isEmpty && !(mail.place == .role("drafts") && !mail.localDrafts.isEmpty) {
                emptyNote
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if mail.place == .role("drafts") {
                                ForEach(mail.localDrafts) { draft in MailDraftRow(draft: draft) }
                            }
                            ForEach(groups) { group in
                                MailListHeader(title: group.title, account: group.account, unread: group.rows.reduce(0) { $0 + ($1.unread > 0 ? 1 : 0) })
                                ForEach(group.rows) { row in
                                    MailListRow(row: row, selected: mail.selection.isEmpty ? row.id == mail.openID && mail.composer == nil : mail.selection.contains(row.id),
                                                compact: mail.prefs.listSize == "compact", showsAccount: mail.rowsNameAccount)
                                        .id(row.id)
                                }
                            }
                        }
                        .padding(.bottom, 10)
                    }
                    .onChange(of: mail.openID) { _, id in
                        if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                    }
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.downArrow, .upArrow]) { press in
            let step = press.key == .downArrow ? 1 : -1
            if press.modifiers.contains(.shift) { mail.extendSelection(step) } else { mail.clearSelection(); mail.selectNext(step) }
            return .handled
        }
        .onKeyPress(.escape) {
            guard !mail.selection.isEmpty else { return .ignored }
            mail.clearSelection()
            return .handled
        }
        .onKeyPress(characters: .init(charactersIn: "jk")) { press in mail.selectNext(press.characters == "j" ? 1 : -1); return .handled }
        .onKeyPress(.delete) { MailActions.trash(); return .handled }
        .onKeyPress(.deleteForward) { MailActions.trash(); return .handled }
        .onAppear { focused = true }
        .onChange(of: mail.listFocus) { _, _ in focused = true }
    }

    private var emptyNote: some View {
        let pop = !mail.accounts.isEmpty && mail.accounts.allSatisfy(\.isPOP)
        let (title, text): (String, String) = switch mail.place {
        case _ where mail.filter != .all && mail.unfiltered > 0:
            (mail.filter == .unread ? "Nothing unread" : "Nothing fits the filter", "Click Show All to see every mail in this list.")
        case .inbox: ("No mail here", "New mail shows here as it comes in.")
        case .role("sent"):
            ("No sent mail here yet", pop ? "This account uses POP, so the server keeps only the inbox. Mail you send from Kea shows here."
                                         : "Mail you send shows here.")
        case .role("archive"):
            ("Nothing is archived yet", pop ? "Archive a conversation (⌃⌘A) and it moves here, out of the inbox. With POP the archive is kept on this Mac."
                                            : "Archive a conversation (⌃⌘A) and it moves here, out of the inbox.")
        case .role("drafts"): ("No drafts", "A mail you start and close without sending waits here.")
        case .role("trash"): ("Trash is empty", "")
        case .role("junk"): ("No junk", "")
        case .needsReply: ("Nothing waits for you", "When a person asks you something, it shows here until you answer.")
        case .waiting: ("Nobody owes you an answer", "A question you sent shows here when \(mail.prefs.waitingDays) days pass with no reply.")
        case .snoozed: ("Nothing is snoozed", "Snooze a conversation and it leaves the inbox until the time you pick.")
        case .screener: ("No new senders", "The first mail from someone new waits here for a yes or no.")
        case .screenedOut: ("Nobody is screened out", "")
        case .search: ("Nothing found", "Try other words, or say it plainly: “invoices from northwind last month”. End with a question mark to get an answer from your mail.")
        default: ("No mail here", "")
        }
        return VStack(spacing: 6) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            if !text.isEmpty { Text(text).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center) }
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The line over a group of rows: a day, or an account with how many of its mails are unread.
struct MailListHeader: View {
    let title: String
    var account: MailAccount?
    var unread = 0

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let account {
                MailAccountMark(account: account, size: 11, weight: .semibold)
            } else {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            }
            if account != nil, unread > 0 {
                Text("\(unread) new").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Which account a mail came to: the icon of the account's desk and the account's name. Plain, no box around it.
struct MailAccountMark: View {
    let account: MailAccount
    var size: CGFloat = 11
    var weight: Font.Weight = .regular

    var body: some View {
        let desk = AppModel.shared.desks.first { $0.id == account.deskID }
        HStack(spacing: 4) {
            Image(systemName: Symbol.filled(desk?.symbol ?? "tray")).font(.system(size: size - 2, weight: .medium))
            Text(account.name).font(.system(size: size, weight: weight)).lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Account \(account.name)")
    }
}

/// One conversation in the list. Every row has the same grid: who and when, what about and which account,
/// then one line of the mail. Pointing at a row shows what you can do with it where the time is.
struct MailListRow: View {
    let row: MailThreadRow
    let selected: Bool
    /// Two lines in place of three.
    var compact = false
    /// The list holds mail of several accounts, and its groups do not name them.
    var showsAccount = false
    private let mail = MailModel.shared
    @State private var pointed = false
    /// The pointer is on the row. (Test runs can show the buttons of every row, to take a picture.)
    private var hovering: Bool {
        #if DEBUG
        if DebugState.mailRowButtons { return true }
        #endif
        return pointed
    }

    /// Room kept at the end of the first line for the time, and for the buttons that take its place.
    private static let actionsWidth: CGFloat = 96

    var body: some View {
        let latest = row.latest
        let unread = row.unread > 0
        let sentByMe = latest.mine && (latest.role == "sent" || latest.role == "drafts")
        let who = sentByMe ? "To: " + (latest.to.first?.shown ?? "") : latest.from.shown
        let subject = latest.subject.isEmpty ? "(no subject)" : latest.subject
        let lit = MailNoticeBoard.shared.lit.contains(latest.id)
        Button {
            mail.click(row, flags: NSApp.currentEvent?.modifierFlags ?? [])
        } label: {
            HStack(alignment: .top, spacing: 0) {
                Circle().fill(unread ? Color.accentColor : .clear).frame(width: 8, height: 8)
                    .frame(width: 22, height: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: compact ? 1 : 2) {
                    // Who and when.
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(who).font(.system(size: 13, weight: unread ? .semibold : .regular)).foregroundStyle(.primary).lineLimit(1)
                        if row.count > 1 { Text("\(row.count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary) }
                        Spacer(minLength: 6)
                        HStack(spacing: 5) {
                            if mail.needsReply.contains(row.id) {
                                Image(systemName: "arrowshape.turn.up.left.fill").font(.system(size: 9)).foregroundStyle(.secondary)
                                    .help("Waits for your answer").accessibilityLabel("Waits for your answer")
                            }
                            if row.flagged { Image(systemName: "flag.fill").font(.system(size: 9)).foregroundStyle(.secondary) }
                            if row.hasAttachments { Image(systemName: "paperclip").font(.system(size: 10)).foregroundStyle(.secondary) }
                            Text(row.snoozedUntil.map { "Back " + MailFormat.short($0) } ?? MailFormat.short(latest.date))
                                .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                        }
                        .fixedSize()
                        .frame(minWidth: Self.actionsWidth, alignment: .trailing)
                        // The buttons take this spot while the pointer is on the row. Nothing moves.
                        .opacity(hovering && !special ? 0 : 1)
                    }
                    // What about, and which account it came to: always at the same spot.
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if compact {
                            (Text(subject).foregroundStyle(.primary) + Text(latest.snippet.isEmpty ? "" : "  " + latest.snippet).foregroundStyle(.secondary))
                                .font(.system(size: 12.5)).lineLimit(1)
                        } else {
                            Text(subject).font(.system(size: 13)).foregroundStyle(.primary).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        if showsAccount, let account = mail.account(latest.account) {
                            MailAccountMark(account: account).layoutPriority(1)
                        }
                    }
                    if !compact {
                        Text(latest.snippet.isEmpty ? " " : latest.snippet).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if mail.place == .screener {
                        HStack(spacing: 8) {
                            Button("Yes") { mail.screen(latest.from.address, yes: true) }.buttonStyle(BarButtonStyle(main: true))
                            Button("No") { mail.screen(latest.from.address, yes: false) }.buttonStyle(BarButtonStyle())
                            Text(latest.from.address).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .padding(.top, 4)
                    } else if mail.place == .screenedOut {
                        Button("Let Them Back In") { mail.screen(latest.from.address, yes: true) }.buttonStyle(BarButtonStyle()).padding(.top, 4)
                    }
                }
            }
            .padding(.leading, 2)
            .padding(.trailing, 10)
            .padding(.vertical, compact ? 6 : 8)
            .background(selected ? Color.primary.opacity(0.075) : (hovering ? Color.primary.opacity(0.035) : .clear), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            // Mail that came in while you look at the list is lit for a moment.
            .background(Color.accentColor.opacity(lit ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .animation(.easeOut(duration: 0.5), value: lit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if hovering, !special {
                MailRowActions(row: row)
                    .padding(.trailing, 8)
                    .padding(.top, compact ? 3 : 5)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 6)
        .onHover { pointed = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .contextMenu {
            // A right-click on one of several picked rows is about all of them.
            if mail.selection.count > 1, mail.selection.contains(row.id) { MailBatchMenu(rows: mail.selectedRows) } else { MailRowMenu(row: row) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(unread ? "Unread. " : "")\(who). \(subject). \(latest.snippet)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// New senders are answered with Yes and No, not filed.
    private var special: Bool { mail.place == .screener || mail.place == .screenedOut }
}

/// What you can do with a row without opening it. It shows in place of the time while the pointer is on the row.
struct MailRowActions: View {
    let row: MailThreadRow
    private let mail = MailModel.shared

    var body: some View {
        let role = row.latest.role
        HStack(spacing: 0) {
            if role == "inbox" {
                button("archivebox.fill", "Archive") { mail.archive(row) }
            } else if ["archive", "all", "trash", "junk"].contains(role) {
                button("tray.and.arrow.down.fill", "Move to the Inbox") { mail.moveToInbox(row) }
            }
            button("trash.fill", role == "trash" ? "Delete for Good…" : "Move to Trash") { mail.trash(row) }
            Menu {
                if row.snoozedUntil != nil { Button("Bring Back Now") { mail.snooze(row, until: nil) } }
                ForEach(MailSnooze.choices(), id: \.title) { choice in
                    Button(choice.title + "    " + choice.note) { mail.snooze(row, until: choice.date) }
                }
            } label: {
                Image(systemName: "moon.fill").font(.system(size: 11, weight: .medium)).frame(width: 24, height: 22).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(.secondary)
            .help("Snooze")
            button(row.unread > 0 ? "envelope.open.fill" : "envelope.badge.fill", row.unread > 0 ? "Mark as Read" : "Mark as Unread") {
                mail.setRead(row.unread > 0, thread: row)
            }
        }
    }

    private func button(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(IconButtonStyle(tint: .secondary, size: 24, iconSize: 11))
            .frame(height: 22)
            .help(help)
            .accessibilityLabel(help)
    }
}

/// The right-click menu of a conversation.
struct MailRowMenu: View {
    let row: MailThreadRow
    private let mail = MailModel.shared

    var body: some View {
        Button("Reply") { mail.openID = row.id; MailActions.reply(all: false) }
        Button("Reply to All") { mail.openID = row.id; MailActions.reply(all: true) }
        Button("Forward") { mail.openID = row.id; MailActions.forward() }
        Divider()
        Button(row.unread > 0 ? "Mark as Read" : "Mark as Unread") { mail.setRead(row.unread > 0, thread: row) }
        Button(row.flagged ? "Remove the Flag" : "Flag") { mail.toggleFlag(row) }
        Menu("Snooze") {
            if row.snoozedUntil != nil { Button("Bring Back Now") { mail.snooze(row, until: nil) } }
            ForEach(MailSnooze.choices(), id: \.title) { choice in
                Button(choice.title + "    " + choice.note) { mail.snooze(row, until: choice.date) }
            }
        }
        Divider()
        if row.latest.role == "inbox" {
            Button("Archive") { mail.archive(row) }
        } else if ["archive", "all", "trash", "junk"].contains(row.latest.role) {
            Button("Move to the Inbox") { mail.moveToInbox(row) }
        }
        Button(row.latest.role == "trash" ? "Delete for Good…" : "Move to Trash") { mail.trash(row) }
        if !row.latest.mine {
            Divider()
            MailSortMenu(rows: [row])
            Button("Keep \(row.latest.from.shown) Out of the Inbox") { mail.screen(row.latest.from.address, yes: false) }
            Button("Show Mail from \(row.latest.from.domain)") { mail.searchText = "from:" + row.latest.from.domain }
        }
    }
}

/// A draft kept on this Mac, at the top of Drafts.
struct MailDraftRow: View {
    let draft: MailOutgoing
    private let mail = MailModel.shared
    @State private var hovering = false

    var body: some View {
        Button { mail.composer = MailComposer(reopening: draft) } label: {
            HStack(alignment: .top, spacing: 0) {
                Image(systemName: "pencil").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 22, height: 18)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(draft.recipients.isEmpty ? "No one yet" : "To: " + draft.recipients.joined(separator: ", "))
                            .font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(MailFormat.short(draft.created)).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Text(draft.subject.isEmpty ? "(no subject)" : draft.subject).font(.system(size: 13)).lineLimit(1)
                    Text("Draft on this Mac").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 2).padding(.trailing, 10).padding(.vertical, 7)
            .background(hovering ? Color.primary.opacity(0.035) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .onHover { hovering = $0 }
        .contextMenu { Button("Delete Draft") { mail.cancelOutgoing(draft, reopen: false) } }
    }
}

/// Send Later: mail that waits for its time, and mail that could not be sent.
struct MailOutboxList: View {
    private let mail = MailModel.shared

    var body: some View {
        let waiting = mail.outbox.filter { $0.state != "draft" }
        if waiting.isEmpty {
            VStack(spacing: 6) {
                Text("Nothing is waiting to go").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                Text("Pick Send Later when you write, and the mail waits here until its time.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(waiting) { out in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("To: " + out.recipients.joined(separator: ", ")).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Spacer(minLength: 6)
                                Text(out.state == "failed" ? "Not sent" : MailFormat.when(out.sendAt)).font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            Text(out.subject.isEmpty ? "(no subject)" : out.subject).font(.system(size: 13)).lineLimit(1)
                            if !out.error.isEmpty { Text(out.error).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2) }
                            HStack(spacing: 8) {
                                Button("Send Now") { mail.sendNow(out) }.buttonStyle(BarButtonStyle())
                                Button("Edit") { mail.cancelOutgoing(out, reopen: true) }.buttonStyle(BarButtonStyle())
                                Button("Delete") { mail.cancelOutgoing(out, reopen: false) }.buttonStyle(BarButtonStyle())
                            }
                            .padding(.top, 4)
                            .disabled(out.state == "sending")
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
