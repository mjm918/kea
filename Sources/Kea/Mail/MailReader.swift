import AppKit
import KeaCore
import SwiftUI

/// The open conversation: its subject, a line of facts about it, each mail, and a place to answer.
struct MailReader: View {
    @Environment(\.theme) private var theme
    private let mail = MailModel.shared

    var body: some View {
        let messages = mail.messages
        ScrollView {
            // Each mail is a card of its own; the space between them does what a line used to.
            VStack(alignment: .leading, spacing: 8) {
                header(messages)
                MailSummaryBox()
                ForEach(messages) { message in
                    if mail.expanded.contains(message.id) {
                        MailMessageCard(message: message, canFold: messages.count > 1)
                    } else {
                        MailFoldedRow(message: message)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 14)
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
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 10)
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

/// An earlier mail of the conversation, folded to one line. A click opens it.
struct MailFoldedRow: View {
    let message: MailRow
    private let mail = MailModel.shared
    @State private var hovering = false

    var body: some View {
        Button { mail.toggle(message) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(message.mine ? "You" : message.from.shown).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary).lineLimit(1).layoutPriority(1)
                Text(message.snippet).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                if message.hasAttachments { Image(systemName: "paperclip").font(.system(size: 10)).foregroundStyle(.secondary) }
                Text(MailFormat.short(message.date)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
            }
            .padding(.horizontal, 16)
            .frame(height: 42)
            .mailBox(radius: 14, lift: hovering ? 1.5 : 0.7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Show this mail")
    }
}

/// One mail, open: who sent it, what Kea found out about it, the mail itself and its files.
struct MailMessageCard: View {
    let message: MailRow
    let canFold: Bool
    private let mail = MailModel.shared
    @State private var height: CGFloat = 60

    var body: some View {
        let body = mail.bodies[message.id]
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Text(MailFormat.initials(message.mine ? MailPerson(name: "You", address: "") : message.from))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.8))
                    .frame(width: 34, height: 34)
                    .background(Color.primary.opacity(0.1), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(message.mine ? "You" : message.from.shown).font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
                    Text(addressLine).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
                }
                Spacer(minLength: 8)
                Text(MailFormat.when(message.date)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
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
                        Button("Show Pictures") { mail.showPictures(message, always: false) }.buttonStyle(MailLinkStyle())
                        Button("Always from This Sender") { mail.showPictures(message, always: true) }.buttonStyle(MailLinkStyle())
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .mailBox(radius: 10)
                }
                if let invite = body.invite { MailInviteCard(invite: invite, message: message) }
                if let missing = body.missing {
                    MailNote(symbol: "icloud.slash.fill", text: missing)
                } else {
                    MailPage(html: body.html, allowRemote: body.allowRemote, account: message.account, height: $height)
                        .frame(height: height)
                        .background(body.isPlain ? Color.clear : Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .clipShape(RoundedRectangle(cornerRadius: body.isPlain ? 0 : 10, style: .continuous))
                }
                ForEach(body.cards) { card in MailCardView(card: card, account: message.account) }
                ForEach(body.dates) { date in MailDateCard(date: date, message: message) }
                if let unsubscribe = body.unsubscribe {
                    HStack(spacing: 6) {
                        Text("This is a mailing list.").font(.system(size: 12)).foregroundStyle(.secondary)
                        Button("Unsubscribe") { MailActions.unsubscribe(unsubscribe, message: message) }.buttonStyle(MailLinkStyle())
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
        let to = message.to.map { mail.ownAddresses.contains($0.address.lowercased()) ? "you" : $0.shown }
        var names = Array(to.prefix(3))
        if to.count > 3 { names.append("\(to.count - 3) more") }
        let target = names.isEmpty ? "" : " to " + names.joined(separator: ", ")
        return (message.mine ? (mail.account(message.account)?.address ?? message.from.address) : message.from.address) + target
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

/// Something that opens or does a thing: it looks like a link.
struct MailLinkStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(Color.accentColor.opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4))
            .underline(hovering && enabled)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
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
                Button(label) { MailLinkOpener.open(link, account: account) }.buttonStyle(MailLinkStyle())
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
