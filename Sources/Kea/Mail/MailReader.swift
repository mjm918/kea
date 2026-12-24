import AppKit
import KeaCore
import SwiftUI

/// The open conversation: its subject, a line of facts about it, each mail in its place, and a place to answer.
///
/// A conversation is read as a row of mails in order. Each has its number, a new day gets a line, read mails
/// fold to one line (a long row of them to one line for all), and a mail says so when it answers an older mail
/// or when somebody joined or was left out. What a mail only repeats from the mails before it is folded away
/// inside the mail itself.
struct MailReader: View {
    @Environment(\.theme) private var theme
    private let mail = MailModel.shared
    /// The conversation whose long row of read mails was opened up.
    @State private var unstacked: String?

    var body: some View {
        let messages = mail.messages
        let items = MailTimeline.items(messages, expanded: mail.expanded, own: Set(mail.ownAddresses), newestFirst: mail.prefs.newestFirst,
                                       stacks: unstacked != mail.openID)
        // With a line for each day, a folded mail says its time only.
        let days = items.contains { if case .day = $0 { true } else { false } }
        ScrollViewReader { proxy in
            ScrollView {
                // Each mail is a card of its own; the space between them does what a line used to.
                VStack(alignment: .leading, spacing: 8) {
                    header(messages)
                    MailSummaryBox()
                    ForEach(items) { item in
                        switch item {
                        case .day(let day):
                            MailDayLine(day: day)
                        case .stack(let hidden):
                            MailStackRow(hidden: hidden) { unstacked = mail.openID }
                        case .folded(let entry):
                            MailFoldedRow(entry: entry, underDay: days)
                        case .open(let entry):
                            MailMessageCard(entry: entry, canFold: messages.count > 1) { wanted in
                                // The mail this one answers: opened, and brought into view.
                                unstacked = mail.openID
                                mail.unfold(wanted)
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 120_000_000)
                                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("mail-\(wanted.id)", anchor: .top) }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
            }
        }
        // The reply bar floats: the conversation scrolls under it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let last = messages.last(where: { !$0.draft }) {
                MailQuickReply(message: last)
            }
        }
    }

    private func header(_ messages: [MailRow]) -> some View {
        let first = messages.first
        let account = first.flatMap { mail.account($0.account) }
        let desk = first.flatMap { mail.desk(of: $0.account) }
        let latestBody = messages.last(where: { !$0.mine }).flatMap { mail.bodies[$0.id] }
        let trackers = messages.compactMap { mail.bodies[$0.id]?.trackers }.reduce(0, +)
        return VStack(alignment: .leading, spacing: 8) {
            Text(first?.subject.isEmpty == false ? first!.subject : "(no subject)")
                .font(.system(size: 22, weight: .bold)).foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                Text(people(messages)).lineLimit(1)
                Text(messages.count == 1 ? "1 message" : "\(messages.count) messages").lineLimit(1)
                if let account {
                    Label(account.name, systemImage: Symbol.filled(desk?.symbol ?? "tray"))
                        .labelStyle(.titleAndIcon).lineLimit(1)
                        .help(desk.map { "This mail came to \(account.address). Its links open in the \($0.name) desk." } ?? account.address)
                }
                switch latestBody?.check {
                case .checked(let domain):
                    Label("Sender checked", systemImage: "checkmark.shield.fill").labelStyle(.titleAndIcon).lineLimit(1)
                        .help("Your mail provider checked that this really came from \(domain).")
                case .failed(let why):
                    Label("Sender not proven", systemImage: "exclamationmark.shield.fill").labelStyle(.titleAndIcon).lineLimit(1).help(why)
                default: EmptyView()
                }
                if trackers > 0 {
                    Text(trackers == 1 ? "1 tracker blocked" : "\(trackers) trackers blocked").lineLimit(1)
                        .help("Tiny hidden pictures that tell the sender when and where you opened the mail. Kea never loads them.")
                }
                Spacer(minLength: 0)
                if messages.count > 1 { orderMenu(messages) }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            // The group its newest mail was put in, and why.
            if let sorted = messages.last(where: { !$0.mine && $0.role == "inbox" }) { MailSortLine(message: sorted) }
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 10)
    }

    /// Which mail comes first, and all mails open or folded at once.
    private func orderMenu(_ messages: [MailRow]) -> some View {
        let allOpen = messages.allSatisfy { mail.expanded.contains($0.id) }
        return Menu {
            Picker("Order", selection: Binding(get: { mail.prefs.newestFirst }, set: { mail.prefs.newestFirst = $0 })) {
                Text("Oldest Mail First").tag(false)
                Text("Newest Mail First").tag(true)
            }
            .pickerStyle(.inline)
            Divider()
            Button("Open Every Mail") { unstacked = mail.openID; mail.unfoldAll(true) }.disabled(allOpen)
            Button("Fold All but the Newest") { mail.unfoldAll(false) }.disabled(mail.expanded.count <= 1)
        } label: {
            HStack(spacing: 5) {
                Text(mail.prefs.newestFirst ? "Newest First" : "Oldest First").font(.system(size: 12, weight: .medium)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(.primary.opacity(0.8))
            .padding(.horizontal, 9).frame(height: 22)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("The order of the mails in a conversation, and all of them open or folded")
    }

    private func people(_ messages: [MailRow]) -> String {
        var names: [String] = []
        var you = false
        for message in messages {
            if message.mine { you = true } else if !names.contains(message.from.shown) { names.append(message.from.shown) }
            if message.to.contains(where: { mail.ownAddresses.contains($0.address.lowercased()) }) { you = true }
        }
        var shown = Array(names.prefix(3))
        if names.count > 3 { shown.append("\(names.count - 3) more") }
        if you { shown.append("you") }
        if shown.count <= 1 { return shown.first ?? "" }
        return shown.dropLast().joined(separator: ", ") + " and " + shown.last!
    }
}

/// Where a new day starts in a conversation.
struct MailDayLine: View {
    let day: Date

    private static let near: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEE d MMMM")
        return f
    }()
    private static let far: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEE d MMMM yyyy")
        return f
    }()

    static func words(_ day: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return (calendar.component(.year, from: day) == calendar.component(.year, from: now) ? near : far).string(from: day)
    }

    var body: some View {
        Text(Self.words(day))
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Read mails in the middle of a long conversation, behind one line. A click shows them.
struct MailStackRow: View {
    let hidden: [MailTimelineEntry]
    let show: () -> Void
    @State private var hovering = false

    var body: some View {
        let numbers = hidden.map(\.number)
        let from = numbers.min() ?? 0, to = numbers.max() ?? 0
        var names: [String] = []
        for entry in hidden {
            let name = entry.message.mine ? "you" : entry.message.from.shown
            if !names.contains(name) { names.append(name) }
        }
        let who = names.count <= 3 ? names.joined(separator: ", ") : names.prefix(3).joined(separator: ", ") + " and \(names.count - 3) more"
        return Button(action: show) {
            HStack(spacing: 10) {
                Image(systemName: "rectangle.stack.fill").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).frame(width: 22)
                Text("Show Mails \(from) to \(to)").font(.system(size: 13, weight: .medium)).foregroundStyle(.primary).lineLimit(1).layoutPriority(1)
                Text("from " + who).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 16)
            .frame(height: 36)
            .mailBox(radius: 12, lift: hovering ? 1.5 : 0.7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(hidden.count) mails you have read")
    }
}

/// The round badge with a sender's letters.
struct MailFace: View {
    let message: MailRow
    var size: CGFloat = 34

    var body: some View {
        Text(MailFormat.initials(message.mine ? MailPerson(name: "You", address: "") : message.from))
            .font(.system(size: size * 0.36, weight: .semibold)).foregroundStyle(.primary.opacity(0.8))
            .frame(width: size, height: size)
            .background(Color.primary.opacity(0.1), in: Circle())
            .accessibilityHidden(true)
    }
}

/// An earlier mail of the conversation, folded to one line. A click opens it.
struct MailFoldedRow: View {
    let entry: MailTimelineEntry
    /// The row stands under a line that names its day.
    var underDay = false
    private let mail = MailModel.shared
    @State private var hovering = false

    var body: some View {
        let message = entry.message
        Button { mail.toggle(message) } label: {
            HStack(alignment: .center, spacing: 10) {
                MailFace(message: message, size: 22)
                Text(message.mine ? "You" : message.from.shown).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary).lineLimit(1).layoutPriority(1)
                Text(message.snippet).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                if message.hasAttachments { Image(systemName: "paperclip").font(.system(size: 10)).foregroundStyle(.secondary) }
                Text(underDay ? MailFormat.clock(message.date) : MailFormat.short(message.date)).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
            }
            .padding(.horizontal, 16)
            .frame(height: 42)
            .mailBox(radius: 14, lift: hovering ? 1.5 : 0.7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(entry.count > 1 ? "Mail \(entry.number) of \(entry.count). Click to show it." : "Show this mail")
        .accessibilityLabel("Mail \(entry.number) of \(entry.count), from \(message.mine ? "you" : message.from.shown). \(message.snippet)")
    }
}

/// One mail, open: who sent it and to whom, its place in the conversation, what Kea found out about it, the
/// mail itself and its files.
struct MailMessageCard: View {
    let entry: MailTimelineEntry
    let canFold: Bool
    /// Brings another mail of the conversation into view.
    var show: (MailRow) -> Void = { _ in }
    private var message: MailRow { entry.message }
    private let mail = MailModel.shared
    @State private var height: CGFloat
    /// Everybody on the mail is listed, each with their address.
    @State private var showsPeople = false

    init(entry: MailTimelineEntry, canFold: Bool, show: @escaping (MailRow) -> Void = { _ in }) {
        self.entry = entry
        self.canFold = canFold
        self.show = show
        // A mail that was open before gets its room at once.
        _height = State(initialValue: MailPageHeights.height(of: entry.message.id) ?? 60)
        #if DEBUG
        _showsPeople = State(initialValue: DebugState.mailPeopleOpen)
        #endif
    }

    var body: some View {
        let body = mail.bodies[message.id]
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                MailFace(message: message)
                VStack(alignment: .leading, spacing: 3) {
                    Text(message.mine ? "You" : message.from.shown).font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
                    Button { showsPeople.toggle() } label: {
                        HStack(spacing: 4) {
                            Text(addressLine).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                                .rotationEffect(.degrees(showsPeople ? 180 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(showsPeople ? "Hide the list of people" : "Show everybody on this mail, with their addresses")
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    if entry.count > 1 {
                        Text("\(entry.number) of \(entry.count)").font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                            .help("The place of this mail in the conversation, counted from the oldest")
                    }
                    Text(MailFormat.when(message.date)).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
                .fixedSize()
                Menu {
                    Button("Reply") { MailActions.reply(all: false, to: message) }
                    Button("Reply to All") { MailActions.reply(all: true, to: message) }
                    Button("Forward") { MailActions.forward(message) }
                    Divider()
                    Button(message.seen ? "Mark as Unread" : "Mark as Read") { mail.setRead(!message.seen, mails: [message]) }
                    Button("Copy the Sender’s Address") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(message.from.address, forType: .string)
                        AppModel.shared.toast("Copied \(message.from.address)")
                    }
                    Button("Show Mail from \(message.from.domain)") { mail.searchText = "from:" + message.from.domain }
                    Divider()
                    Button("Save the Mail as a File…") { MailActions.saveSource(message) }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary).frame(width: 24, height: 20).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("More for this mail")
            }
            .contentShape(Rectangle())
            .onTapGesture { if canFold { mail.toggle(message) } }

            if showsPeople { MailPeopleLines(message: message) }
            if entry.answers != nil || !entry.added.isEmpty || !entry.dropped.isEmpty { placeLines }

            if let body {
                ForEach(body.warnings, id: \.self) { warning in
                    MailNote(symbol: "exclamationmark.triangle.fill", text: warning)
                }
                if body.heldPictures > 0 {
                    HStack(spacing: 12) {
                        Image(systemName: "photo.fill").font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(body.heldPictures == 1 ? "1 picture was not loaded, so the sender cannot tell you opened this." : "\(body.heldPictures) pictures were not loaded, so the sender cannot tell you opened this.")
                            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        HStack(spacing: 6) {
                            Button("Show Pictures") { mail.showPictures(message, always: false) }
                            Button("Always from This Sender") { mail.showPictures(message, always: true) }
                        }
                        .buttonStyle(BarButtonStyle(small: true)).fixedSize()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .mailBox(radius: 10)
                }
                if let invite = body.invite { MailInviteCard(invite: invite, message: message) }
                if let missing = body.missing {
                    MailNote(symbol: "icloud.slash.fill", text: missing)
                } else {
                    MailPage(html: body.html, allowRemote: body.allowRemote, account: message.account, id: message.id, height: $height)
                        .frame(height: height)
                        .background(body.isPlain ? Color.clear : Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .clipShape(RoundedRectangle(cornerRadius: body.isPlain ? 0 : 10, style: .continuous))
                }
                ForEach(body.cards) { card in MailCardView(card: card, account: message.account) }
                ForEach(body.dates) { date in MailDateCard(date: date, message: message) }
                if let unsubscribe = body.unsubscribe {
                    HStack(spacing: 6) {
                        Text("This is a mailing list.").font(.system(size: 12)).foregroundStyle(.secondary)
                        Button("Unsubscribe") { MailActions.unsubscribe(unsubscribe, message: message) }.buttonStyle(BarButtonStyle(small: true)).fixedSize()
                            .help(unsubscribe.oneClick ? "Kea tells the list to stop, without opening its page." : "Opens the list’s own page to stop its mail.")
                    }
                }
                if !body.files.isEmpty {
                    MailFlow(spacing: 8) {
                        ForEach(body.files) { file in MailFileBox(file: file, message: message) }
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Getting this mail…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(height: 40)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .mailBox(radius: 14)
        .onAppear { mail.loadBody(message) }
    }

    private var addressLine: String {
        let own = mail.ownAddresses
        let to = (message.to + message.cc).map { own.contains($0.address.lowercased()) ? "you" : $0.shown }
        var names = Array(to.prefix(3))
        if to.count > 3 { names.append("\(to.count - 3) more") }
        let target = names.isEmpty ? "" : " to " + names.joined(separator: ", ")
        return (message.mine ? (mail.account(message.account)?.address ?? message.from.address) : message.from.address) + target
    }

    /// What sets this mail apart from a plain next step: it answers an older mail, or the people changed.
    private var placeLines: some View {
        MailFlow(spacing: 8) {
            if let parent = entry.answers {
                Button { show(parent) } label: {
                    Label("Answers Mail \(entry.answersNumber ?? 0), from \(parent.mine ? "you" : parent.from.shown)", systemImage: "arrowshape.turn.up.left.fill")
                        .labelStyle(.titleAndIcon).lineLimit(1)
                }
                .buttonStyle(BarButtonStyle(small: true)).fixedSize()
                .help("This mail does not answer the mail before it, but the one of \(MailFormat.when(parent.date)). Click to see that mail.")
            }
            if !entry.added.isEmpty {
                MailPlaceNote(symbol: "person.fill.badge.plus", text: "Added: " + Self.names(entry.added))
                    .help(entry.added.map(\.address).joined(separator: ", "))
            }
            if !entry.dropped.isEmpty {
                MailPlaceNote(symbol: "person.fill.badge.minus", text: "Left out: " + Self.names(entry.dropped))
                    .help(entry.dropped.map(\.address).joined(separator: ", "))
            }
        }
        .padding(.leading, 46)
    }

    private static func names(_ people: [MailPerson]) -> String {
        let shown = people.prefix(3).map(\.shown).joined(separator: ", ")
        return people.count > 3 ? shown + " and \(people.count - 3) more" : shown
    }
}

/// A short fact about a mail's place in its conversation: who joined, who was left out.
struct MailPlaceNote: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10, weight: .medium))
            Text(text).font(.system(size: 12)).lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .frame(height: 22)
    }
}

/// Everybody on a mail, each with their address: who sent it, who got it, who got a copy, and when.
struct MailPeopleLines: View {
    let message: MailRow
    private let mail = MailModel.shared

    private static let full: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .full
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            row("From", [message.from])
            if !message.to.isEmpty { row("To", message.to) }
            if !message.cc.isEmpty { row("Copy", message.cc) }
            GridRow {
                Text("Sent").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                Text(Self.full.string(from: message.date)).foregroundStyle(.primary.opacity(0.85))
            }
        }
        .font(.system(size: 12))
        .textSelection(.enabled)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .mailBox(radius: 10)
        .padding(.leading, 46)
    }

    private func row(_ title: String, _ people: [MailPerson]) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(people.map { $0.name.isEmpty || $0.name == $0.address ? $0.address : "\($0.name) <\($0.address)>" }.joined(separator: ", "))
                .foregroundStyle(.primary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A quiet line of warning or news inside a mail.
struct MailNote: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            Text(text).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .mailBox(radius: 10)
    }
}

/// An attached file: its name, what it is, and a link that opens it in a tab.
struct MailFileBox: View {
    let file: MailBodyFile
    let message: MailRow

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: MailBodyFile.symbol(for: file.type, name: file.name)).font(.system(size: 18, weight: .medium)).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                Text(file.note).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: 260, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            Button("Open in Kea") { MailActions.open(file, message: message) }.buttonStyle(MailBarStyle())
                .padding(.leading, 6)
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
        .mailBox(radius: 10, lift: 1.3)
        .contextMenu {
            Button("Open in Kea") { MailActions.open(file, message: message) }
            Button("Save to Downloads") { MailActions.save(file, message: message) }
            if file.isPDF { Button("Sign and Reply") { MailActions.open(file, message: message) } }
        }
        .onDrag { MailActions.dragItem(file, message: message) }
        .help("Open \(file.name) in a tab. Right-click for more.")
    }
}

/// A fact Kea pulled out of a mail: a parcel, a trip, a receipt.
struct MailCardView: View {
    let card: MailBodyCard
    let account: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: card.symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(card.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(card.detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            if let link = card.link, let label = card.linkLabel {
                Button(label) { MailLinkOpener.open(link, account: account) }.buttonStyle(BarButtonStyle(small: true)).fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
        .mailBox(radius: 10, lift: 1.3)
    }
}

/// Lays boxes out in rows, wrapping to the next row when one is full.
struct MailFlow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = place(in: proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placed = place(in: bounds.width, subviews)
        for (index, point) in placed.points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func place(in width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], width: CGFloat, height: CGFloat) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (points, widest, y + rowHeight)
    }
}

/// Under the conversation: short answers made for you, and a field to type your own.
struct MailQuickReply: View {
    let message: MailRow
    private let mail = MailModel.shared
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        let account = mail.account(message.account)
        let who = message.mine ? (message.to.first?.shown ?? "") : message.from.shown
        VStack(alignment: .leading, spacing: 10) {
            MailQuickReplies(message: message) { picked in
                text = picked
                typing = true
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Reply to \(who) from \(account?.name ?? "this account")", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineLimit(1...8)
                    .focused($typing)
                    .padding(.vertical, 6)
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        send()
                        return .handled
                    }
                Button { MailActions.reply(all: false, to: message, text: text); text = "" } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(IconButtonStyle(tint: .secondary, size: 28, iconSize: 11))
                .help("Open the full window to add people, files or a later time")
                Button("Send") { send() }
                    .buttonStyle(BarButtonStyle(main: true))
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Send (⌘Return). You get a few seconds to undo.")
            }
            .padding(.leading, 6)
        }
        .padding(10)
        .mailFloat()
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .padding(.top, 6)
        .onChange(of: mail.replyFocus) { _, _ in typing = true }
        // Short answers are made here, where there is always a view: the row of them is empty until they come.
        .task(id: message.id) { MailSmart.makeReplies(for: message) }
    }

    private func send() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        MailActions.sendReply(to: message, text: words)
        text = ""
    }
}
