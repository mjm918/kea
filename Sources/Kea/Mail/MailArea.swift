import AppKit
import KeaCore
import SwiftUI

/// How Mail fits the width it is given. Wide: the list beside the reader. Narrow: one of them at a time.
struct MailFit: Equatable {
    /// One column: the list, or what you opened from it.
    let single: Bool
    /// The list's width when it sits beside the reader.
    let list: CGFloat

    init(width: CGFloat) {
        // Side by side takes the list, the three groups of buttons and a search field at its smallest.
        single = width < 700
        list = min(MailArea.listWidth, max(260, width - 440))
    }
}

/// Mail in the window: one toolbar band over two columns, the list of conversations and the one you read.
/// In a narrow window the two columns become one: the list, then the conversation with a way back.
struct MailArea: View {
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The window's close, minimise and zoom buttons sit over the left end.
    let lightsOverlap: Bool
    private let mail = MailModel.shared

    static let listWidth: CGFloat = 372

    /// Something is open beside the list: a mail being written, an answer, or a conversation.
    @MainActor static var detailOpen: Bool {
        let mail = MailModel.shared
        // While conversations are being picked the list stays: in one column it is the only place to pick them.
        return mail.composer != nil || MailSmartState.shared.answer != nil || (mail.openID != nil && !mail.messages.isEmpty && mail.selection.isEmpty)
    }

    var body: some View {
        // Mail takes the width it is given and no more: it never pushes the sidebar or a side panel off the window.
        GeometryReader { box in
            content(MailFit(width: box.size.width))
                .frame(width: box.size.width, height: box.size.height)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                // The bars over a page are not here: Mail takes the page's place.
                if let text = browser.toast { ToastBar(text: text) }
                MailDoneBar()
                MailUndoBar()
            }
            .padding(.bottom, 22).padding(.horizontal, 16)
            .animation(reduceMotion ? nil : theme.spring, value: browser.toast)
            .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.1), value: mail.done == nil)
        }
        .overlay {
            if let adding = mail.adding {
                ZStack {
                    // Dims the mail behind the card. A click on it does nothing: a half-typed password must not be lost.
                    Color.black.opacity(0.18).contentShape(Rectangle()).onTapGesture {}
                    ScrollViewReader { proxy in
                        ScrollView { MailAddCard(model: adding, scroll: proxy).padding(.vertical, 30).padding(.horizontal, 12) }
                            .scrollBounceBehavior(.basedOnSize)
                    }
                }
                .transition(.opacity)
            }
        }
        .overlay {
            if let grouping = mail.grouping {
                ZStack {
                    // Dims the mail behind the card. A click on it does nothing: half-typed words must not be lost.
                    Color.black.opacity(0.18).contentShape(Rectangle()).onTapGesture {}
                    ScrollView { MailGroupCard(model: grouping).padding(.vertical, 30).padding(.horizontal, 12) }
                        .scrollBounceBehavior(.basedOnSize)
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.12), value: mail.adding == nil)
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.12), value: mail.grouping == nil)
        .onAppear {
            mail.start()
            // The views that show mail are made ahead, so the first mail opens at once.
            MailPagePool.shared.warm()
        }
    }

    @ViewBuilder
    private func content(_ fit: MailFit) -> some View {
        let welcome = mail.accounts.isEmpty || mail.lockProblem != nil
        let detail = Self.detailOpen
        VStack(spacing: 0) {
            MailToolbar(lightsOverlap: lightsOverlap, fit: fit, detail: detail, bare: welcome)
            if let problem = mail.lockProblem {
                MailLockedView(problem: problem)
            } else if welcome {
                // No card: like the start page, it sits on the window's own glass.
                MailWelcome()
            } else {
                // Two panes on the window's glass, with the glass showing between them.
                HStack(spacing: 8) {
                    if !fit.single || !detail {
                        MailList()
                            .frame(width: fit.single ? nil : fit.list)
                            .mailPane()
                    }
                    if !fit.single || detail {
                        Group {
                            if let composer = mail.composer {
                                MailComposerView(composer: composer)
                                    .id(composer.id)
                                    .transition(.opacity)
                            } else if let answer = MailSmartState.shared.answer {
                                MailAnswerPane(answer: answer)
                                    .transition(.opacity)
                            } else if !mail.selection.isEmpty {
                                MailEmptyPane(symbol: "checklist.checked",
                                              title: mail.selection.count == 1 ? "1 Conversation Selected" : "\(mail.selection.count) Conversations Selected",
                                              text: "What you do now is done to all of them. ⌘-click adds or takes one, ⇧-click takes a run, Esc stops.")
                            } else if mail.place == .sendLater {
                                MailEmptyPane(symbol: "clock.fill", title: "Send Later", text: "Mail you asked Kea to send later waits here. Nothing leaves before its time.")
                            } else if mail.place == .followUps {
                                MailEmptyPane(symbol: "bell.badge.fill", title: "Follow-ups",
                                              text: "Mail you sent and want an answer to. When the answer comes, its reminder goes away by itself.")
                            } else if mail.openID != nil, !mail.messages.isEmpty {
                                MailReader()
                                    .id(mail.openID)
                                    .transition(.opacity)
                            } else {
                                MailEmptyPane(symbol: "envelope.open.fill", title: "No Conversation Selected",
                                              text: mail.threads.isEmpty ? "" : "Pick a conversation to read it here. ↑ and ↓ move through the list.")
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .mailPane()
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }
}

extension MailActions {
    /// Closes what is open over the conversation: the mail being written (kept as a draft unless it is empty), or an answer.
    /// - Returns: false when neither was open.
    @MainActor @discardableResult
    static func closeFront() -> Bool {
        let mail = MailModel.shared
        if let composer = mail.composer {
            // A mail with nothing written in it is not worth a draft.
            if composer.isEmpty { mail.store.removeOutgoing(id: composer.id) } else { composer.keepDraft() }
            mail.composer = nil
            mail.reload()
            return true
        }
        if MailSmartState.shared.answer != nil {
            MailSmartState.shared.answer = nil
            return true
        }
        return false
    }

    /// In one column: leaves what is open and shows the list again.
    @MainActor static func back() {
        if !closeFront() { MailModel.shared.openID = nil }
    }
}

/// What the reader's side shows when there is nothing to read.
struct MailEmptyPane: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
            if !text.isEmpty {
                Text(text).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 320)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Mail with no account yet. Like the start page it sits on the window's own glass: what Mail is, and the
/// one button that starts it.
struct MailWelcome: View {
    @Environment(\.theme) private var theme
    private let mail = MailModel.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(spacing: 0) {
            Image(systemName: "envelope.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(theme.ink.opacity(0.9))
                .frame(width: 62, height: 62)
                .glassEffect(.regular.tint(theme.ink.opacity(0.04)), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .accessibilityHidden(true)
            Text("Every inbox in one place")
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .foregroundStyle(theme.ink.opacity(0.92))
                .multilineTextAlignment(.center)
                .padding(.top, 18)
            Text("Gmail, Outlook, iCloud, Fastmail, Yahoo and any mail with IMAP, side by side.")
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundStyle(theme.ink.opacity(0.5))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 12) {
                line("lock.fill", "Mail saved on this Mac is locked. Its key and your passwords stay in the Mac’s Keychain.")
                line("eye.slash.fill", "Tracking pictures are blocked, and each sender is checked.")
                line("key.fill", "Sign-in codes and links from your mail are ready in the tab that asked.")
                HStack {
                    Spacer(minLength: 0)
                    // The main button comes last.
                    Button("Add an Account…") { mail.adding = MailAddModel() }
                        .buttonStyle(BarButtonStyle(main: true))
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 14)
            .frame(maxWidth: 600)
            .glassBehind(.regular.tint(theme.ink.opacity(0.05)), in: shape)
            .overlay(shape.strokeBorder(theme.ink.opacity(0.1), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.16), radius: 24, y: 10)
            .padding(.top, 34)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 50)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func line(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).frame(width: 20).foregroundStyle(theme.ink.opacity(0.6))
            Text(text).font(.system(size: theme.size + 1, design: .rounded)).foregroundStyle(theme.ink.opacity(0.86)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Shown in place of the mail when the saved mail could not be unlocked. Nothing is fetched until it opens.
struct MailLockedView: View {
    let problem: MailLockProblem
    @Environment(\.theme) private var theme
    private let mail = MailModel.shared

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "lock.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(theme.ink.opacity(0.9))
                .frame(width: 62, height: 62)
                .glassEffect(.regular.tint(theme.ink.opacity(0.04)), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .accessibilityHidden(true)
            Text(problem.title)
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .foregroundStyle(theme.ink.opacity(0.92))
                .multilineTextAlignment(.center)
                .padding(.top, 18)
            Text(problem.text)
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(theme.ink.opacity(0.6))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460)
                .padding(.top, 6)
            HStack(spacing: 8) {
                if problem == .files {
                    Button("Start Fresh") { mail.unlockAgain(startFresh: true) }
                        .buttonStyle(BarButtonStyle())
                }
                // The main button comes last.
                Button("Try Again") { mail.unlockAgain() }
                    .buttonStyle(BarButtonStyle(main: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 20)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 50)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The band over both columns. The list's name sits at its start, over the list; what you can do with the open
/// conversation sits over the reader; the search field is last, at the far right. When the band gets narrow the
/// search field gives way first, then the list; in one column an open conversation gets the band to itself.
struct MailToolbar: View {
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    let lightsOverlap: Bool
    var fit = MailFit(width: 1200)
    /// Something is open beside the list.
    var detail = false
    /// No account yet: the name only, nothing to press.
    var bare = false
    private let mail = MailModel.shared
    @FocusState private var searching: Bool

    var body: some View {
        let ink = chrome.ink.opacity(0.86)
        let picking = !mail.selection.isEmpty
        // Answering is for one conversation. Filing works on everything that is picked.
        let thread = mail.composer == nil && !picking ? mail.openThread : nil
        let acting = mail.actingRows
        // In one column an open conversation takes the band: a way back, then what you can do with it.
        let reading = fit.single && detail && !bare
        HStack(spacing: 8) {
            if reading {
                HStack(spacing: 4) {
                    if browser.leftPanel != Builtins.sidebarPanel { SidebarToggle(tint: ink); MailButton(tint: ink) }
                    Button { MailActions.back() } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(IconButtonStyle(tint: ink, size: 28, iconSize: 13))
                        .help("Back to the list")
                        .accessibilityLabel("Back to the list")
                        .noWindowDrag()
                }
                .padding(.leading, lightsOverlap ? browser.windowButtonsRoom - 8 : 4)
            } else {
                // Over the list.
                HStack(spacing: 8) {
                    if browser.leftPanel != Builtins.sidebarPanel { SidebarToggle(tint: ink); MailButton(tint: ink) }
                    if bare {
                        Text("Mail").font(theme.font(1, weight: .semibold, title: true)).foregroundStyle(chrome.ink).lineLimit(1)
                    } else {
                        MailTitleMenu()
                    }
                    if !bare {
                        if !fit.single, case .inbox = mail.place, mail.unread > 0 {
                            Text("\(mail.counts[mail.place] ?? 0) unread").font(theme.font(-1)).foregroundStyle(chrome.ink.opacity(0.6)).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if isWorking {
                            ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 16, height: 16).help("Getting new mail")
                        }
                        MailFilterMenu(tint: ink)
                    }
                }
                .padding(.leading, lightsOverlap ? browser.windowButtonsRoom - 8 : 16)
                .frame(width: fit.single || bare ? nil : fit.list + 1, alignment: .leading)
            }

            // Over the reader.
            if !bare, !fit.single || detail {
                HStack(spacing: 0) {
                    tool("arrowshape.turn.up.left.fill", "Reply (⌘R)", on: thread != nil) { MailActions.reply(all: false) }
                    tool("arrowshape.turn.up.left.2.fill", "Reply to All (⇧⌘R)", on: thread != nil) { MailActions.reply(all: true) }
                    tool("arrowshape.turn.up.right.fill", "Forward (⇧⌘J)", on: thread != nil) { MailActions.forward() }
                }
                .padding(.horizontal, 1)
                .island()
                HStack(spacing: 0) {
                    tool("archivebox.fill", "Archive (⌃⌘A)", on: !acting.isEmpty) { MailActions.archive() }
                    MailSnoozeMenu(thread: acting.first, tint: ink, rows: acting)
                    tool("trash.fill", "Move to Trash (⌘⌫)", on: !acting.isEmpty) { MailActions.trash() }
                }
                .padding(.horizontal, 1)
                .island()
                HStack(spacing: 0) {
                    tool(acting.first?.flagged == true ? "flag.fill" : "flag", acting.first?.flagged == true ? "Remove the Flag (⇧⌘L)" : "Flag (⇧⌘L)", on: !acting.isEmpty) { MailActions.flag() }
                    tool("sparkle", "Summarise or ask about this conversation", on: thread != nil) { MailSmartPanel.toggle() }
                }
                .padding(.horizontal, 1)
                .island()
            }

            Spacer(minLength: bare || fit.single && !detail ? 0 : 8)

            // Last, at the far right: search.
            if reading {
                Button { showSearch() } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(IconButtonStyle(tint: ink, size: 28, iconSize: 13))
                    .help("Search or ask your mail (⌘F)")
                    .accessibilityLabel("Search or ask your mail")
                    .noWindowDrag()
            } else if !bare {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(chrome.ink.opacity(0.55))
                    TextField("Search or ask your mail", text: Binding(get: { mail.searchText }, set: { mail.searchText = $0 }))
                        .textFieldStyle(.plain)
                        .font(theme.font())
                        .focused($searching)
                        .onSubmit { if !MailSmartPanel.askIfQuestion(mail.searchText) { mail.readWithModel() } }
                        .onExitCommand { mail.searchText = ""; searching = false }
                    if mail.searchText.isEmpty {
                        Text("⌘F").font(theme.font(-2)).foregroundStyle(chrome.ink.opacity(0.45)).fixedSize()
                    } else {
                        Button { mail.searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(chrome.ink.opacity(0.45)).help("Clear the search")
                    }
                }
                .padding(.horizontal, 9)
                // The field takes what room there is, up to its full width, before the gap beside it does.
                .frame(minWidth: 120, maxWidth: fit.single ? 200 : 264, minHeight: 28, maxHeight: 28)
                .layoutPriority(1)
                .background(chrome.ink.opacity(searching ? 0.1 : 0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    if searching { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.accent.opacity(0.7), lineWidth: 1.5) }
                }
                .help("Search every account. Say it plainly: “unread invoices from northwind last month”. from:, subject: and is:unread work too.")
                .noWindowDrag()
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .frame(height: browser.stripHeight)
        .background(WindowDragArea())
        .foregroundStyle(ink)
        .onChange(of: mail.searchFocus) { _, _ in showSearch() }
    }

    private var isWorking: Bool { mail.health.values.contains(.working) }

    /// Puts the typing in the search field. In one column with a conversation open, the list comes back first:
    /// the field lives over it.
    private func showSearch() {
        guard fit.single, detail else { searching = true; return }
        MailActions.back()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            searching = true
        }
    }

    private func tool(_ symbol: String, _ help: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(IconButtonStyle(tint: chrome.ink.opacity(0.86), size: 28, iconSize: 13))
            .disabled(!on)
            .help(help)
            .accessibilityLabel(help)
    }
}

/// The filter over the list: all mail, or only the unread, the mail with files, or the mail from people.
/// While one is on the button stays lit, and the list says which.
struct MailFilterMenu: View {
    let tint: Color
    @Environment(\.theme) private var theme
    private let mail = MailModel.shared

    var body: some View {
        let on = mail.filter != .all
        Menu {
            ForEach(MailFilter.allCases, id: \.self) { filter in
                Toggle(filter.title + (filter == .unread ? "    ⇧⌘U" : ""), isOn: Binding(get: { mail.filter == filter }, set: { _ in mail.filter = filter }))
                if filter == .all { Divider() }
            }
        } label: {
            Image(systemName: on ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(on ? theme.accent : tint)
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(on ? "Showing: \(mail.filter.words.lowercased()). Click to change" : "Filter the list: unread, with files, from people")
        .noWindowDrag()
        .accessibilityLabel(on ? "Filter, \(mail.filter.words)" : "Filter")
    }
}

/// Snooze: the moon in the toolbar, with the usual times.
struct MailSnoozeMenu: View {
    let thread: MailThreadRow?
    let tint: Color
    /// Everything the snooze is for. Empty: the one conversation above.
    var rows: [MailThreadRow] = []
    private let mail = MailModel.shared

    private var all: [MailThreadRow] { rows.isEmpty ? (thread.map { [$0] } ?? []) : rows }
    @State private var picking = false
    @State private var picked = Date().addingTimeInterval(86400)

    var body: some View {
        Menu {
            if let thread {
                if thread.snoozedUntil != nil {
                    Button("Bring Back Now") { mail.snooze(all, until: nil) }
                    Divider()
                }
                ForEach(MailSnooze.choices(), id: \.title) { choice in
                    Button { mail.snooze(all, until: choice.date) } label: { Text(choice.title + "    " + choice.note) }
                }
                Divider()
                Button("Pick a Date and Time…") { picking = true }
            }
        } label: {
            Image(systemName: "moon.fill").font(.system(size: 13, weight: .medium)).foregroundStyle(tint.opacity(thread == nil ? 0.4 : 1))
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(thread == nil)
        .help("Snooze: hide it until later (⌃⌘Z)")
        .onChange(of: mail.snoozeAsk) { _, _ in if thread != nil { picking = true } }
        .popover(isPresented: $picking, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Bring it back on").font(.system(size: 13, weight: .medium))
                DatePicker("", selection: $picked, in: Date()..., displayedComponents: [.date, .hourAndMinute]).labelsHidden().datePickerStyle(.field)
                HStack {
                    Spacer()
                    Button("Cancel") { picking = false }
                    Button("Snooze") { mail.snooze(all, until: picked); picking = false }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(14)
            .frame(width: 260)
        }
    }
}

/// The times Snooze and Send Later offer.
enum MailSnooze {
    struct Choice {
        let title: String
        let note: String
        let date: Date
    }

    static func choices(now: Date = Date(), calendar: Calendar = .current) -> [Choice] {
        func at(_ hour: Int, daysAhead: Int) -> Date {
            let day = calendar.date(byAdding: .day, value: daysAhead, to: calendar.startOfDay(for: now)) ?? now
            return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        }
        let hour = calendar.component(.hour, from: now)
        let weekday = calendar.component(.weekday, from: now)
        var out: [Choice] = []
        if hour < 15 { out.append(Choice(title: "Later Today", note: MailFormat.when(now.addingTimeInterval(3 * 3600), now: now), date: now.addingTimeInterval(3 * 3600))) }
        if hour < 17 { out.append(Choice(title: "This Evening", note: MailFormat.when(at(18, daysAhead: 0), now: now), date: at(18, daysAhead: 0))) }
        out.append(Choice(title: "Tomorrow", note: MailFormat.when(at(8, daysAhead: 1), now: now), date: at(8, daysAhead: 1)))
        // Saturday is 7. On a weekend "this weekend" has started, so it is left out.
        if (2...5).contains(weekday) {
            let saturday = at(9, daysAhead: 7 - weekday)
            out.append(Choice(title: "This Weekend", note: MailFormat.when(saturday, now: now), date: saturday))
        }
        let toMonday = (9 - weekday) % 7 == 0 ? 7 : (9 - weekday) % 7
        let monday = at(8, daysAhead: toMonday == 1 ? 8 : toMonday)
        out.append(Choice(title: "Next Week", note: MailFormat.when(monday, now: now), date: monday))
        return out
    }
}

/// "Sent to Linh Tran · Undo · 8 s": the mail has not gone yet, and one click takes it back.
struct MailUndoBar: View {
    private let mail = MailModel.shared

    var body: some View {
        if let out = mail.undoable {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                HStack(spacing: 12) {
                    Text(out.recipients.count == 1 ? "Sending to \(MailUndoBar.name(out))" : "Sending to \(out.recipients.count) people")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                    Button("Undo") { mail.undoSend() }
                        .buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 0.55, green: 0.76, blue: 1))
                        .keyboardShortcut("z", modifiers: [.command, .shift])
                        .help("Take it back and keep writing (⇧⌘Z)")
                    Text("\(mail.undoSecondsLeft) s").font(.system(size: 12)).monospacedDigit().foregroundStyle(.white.opacity(0.7))
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    static func name(_ out: MailOutgoing) -> String { out.recipients.first ?? "" }
}

/// The list's title is a menu: look at one account at a time, and pick how the list is cut up and how tall its rows are.
struct MailTitleMenu: View {
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    private let mail = MailModel.shared
    private let app = AppModel.shared

    var body: some View {
        @Bindable var mail = mail
        Menu {
            if mail.accounts.count > 1 {
                Section("Inboxes") {
                    inbox(nil, "All Inboxes", "tray.2.fill")
                    ForEach(mail.accounts) { account in
                        inbox(account.id, account.name, Symbol.filled(app.desks.first { $0.id == account.deskID }?.symbol ?? "tray"))
                    }
                }
                Picker("Group By", selection: $mail.prefs.listGroup) {
                    Text("Day").tag("day")
                    Text("Account").tag("account")
                }
                .pickerStyle(.inline)
            }
            Button("Add Account…") { mail.adding = MailAddModel() }
            Divider()
            Picker("Rows", selection: $mail.prefs.listSize) {
                Text("Roomy").tag("roomy")
                Text("Compact").tag("compact")
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                Text(mail.place.title).font(theme.font(1, weight: .semibold, title: true)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.55)
            }
            .foregroundStyle(chrome.ink)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Pick an inbox, and how the list is shown")
        .noWindowDrag()
        .accessibilityLabel("\(mail.place.title). List options")
    }

    private func inbox(_ id: String?, _ title: String, _ symbol: String) -> some View {
        let place = MailPlace.inbox(id)
        return Button {
            if !mail.searchText.isEmpty { mail.searchText = "" }
            mail.place = place
        } label: {
            // The Mac draws the tick for the one on screen.
            if mail.place == place { Label(title, systemImage: "checkmark") } else { Label(title, systemImage: symbol) }
        }
    }
}
