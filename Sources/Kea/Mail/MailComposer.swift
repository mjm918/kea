import AppKit
import KeaCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// A file going out with a mail.
struct MailDraftFile: Identifiable, Equatable {
    let id = UUID().uuidString
    var name: String
    var type: String
    var data: Data
    /// Where it came from, in a few words: "Signed in Kea", "From harborair.example".
    var note = ""
}

/// A message being written.
@MainActor @Observable
final class MailComposer: Identifiable {
    /// Also the name its draft is kept under.
    let id: String
    var title = "New Message"
    var account: String
    var to: [MailPerson]
    var cc: [MailPerson] = []
    var bcc: [MailPerson] = []
    var showCc = false
    var subject: String
    /// The text of the mail with its styles: bold, a font, a list. This is what the editor shows and changes.
    var styled: NSAttributedString
    /// The styles at the cursor, and what the format bar does.
    @ObservationIgnored let format = MailFormatter()
    /// The saved signature under this mail, if any.
    var signature: String?
    /// The words of that signature as they were put in: that is how it is found again in the text.
    var signatureIn = ""
    var files: [MailDraftFile] = []
    /// The mail this answers, so the answer lands in the same conversation.
    var inReplyTo = ""
    var references: [String] = []
    var answering: Int64 = 0
    /// The mail being answered or passed on, quoted under your own words when it goes out.
    var quote = ""
    /// The account the quoted mail came to. It may be another one than the account this mail goes out from.
    /// Empty when no mail is quoted, "?" when that is not known. Saved with the draft.
    var quoteAccount = ""
    /// When the draft was last kept on this Mac.
    var savedAt: Date?
    /// The note "Write for Me" was made from, while its text is in the body.
    var writtenFrom: String?
    /// Who wrote it out: "Made on this Mac" or "Made by Claude".
    var writtenBy = ""
    var writing = false
    /// Days to wait for an answer before Kea reminds you. 0 for no reminder.
    var remindDays = 0
    @ObservationIgnored private var lastSaved = ""
    @ObservationIgnored private var saver: Task<Void, Never>?

    init(account: String, to: [MailPerson] = [], subject: String = "", text: String = "") {
        id = UUID().uuidString
        self.account = account
        self.to = to
        self.subject = subject
        let body = NSMutableAttributedString(attributedString: MailRichCodec.attributed(plain: text))
        // The account's signature goes under it, with its styles.
        if let saved = MailModel.shared.signature(for: account) {
            let lines = saved.styled
            if lines.length > 0 {
                body.append(MailRichCodec.attributed(plain: "\n\n"))
                body.append(lines)
                signature = saved.id
                signatureIn = lines.string
            }
        }
        styled = body
    }

    /// The mail's text without its styles. Setting it changes only the part that differs and leaves the styles
    /// of the rest alone: a new signature or a saved reply does not undo the bold you set further up.
    var text: String {
        get { styled.string }
        set {
            let old = styled.string as NSString, new = newValue as NSString
            guard !old.isEqual(to: newValue) else { return }
            let most = min(old.length, new.length)
            var head = 0
            while head < most, old.character(at: head) == new.character(at: head) { head += 1 }
            var tail = 0
            while tail < most - head, old.character(at: old.length - 1 - tail) == new.character(at: new.length - 1 - tail) { tail += 1 }
            // Never cut through a letter made of two parts (an emoji, a letter with its accent).
            if head > 0, head < old.length { head = min(head, old.rangeOfComposedCharacterSequence(at: head).location) }
            if head > 0, head < new.length { head = min(head, new.rangeOfComposedCharacterSequence(at: head).location) }
            while tail > 0, old.rangeOfComposedCharacterSequence(at: old.length - tail).location != old.length - tail
                    || new.rangeOfComposedCharacterSequence(at: new.length - tail).location != new.length - tail { tail -= 1 }
            let changed = NSMutableAttributedString(attributedString: styled)
            let middle = new.substring(with: NSRange(location: head, length: new.length - head - tail))
            changed.replaceCharacters(in: NSRange(location: head, length: old.length - head - tail), with: MailRichCodec.attributed(plain: middle))
            styled = changed
        }
    }

    /// Opens a mail that waited to go out (Undo Send, a draft, Send Later) for writing again.
    init(reopening out: MailOutgoing) {
        id = out.id
        account = out.account
        let parts = MailDraftCodec.read(out)
        title = out.state == "draft" ? "Draft" : "Message"
        to = parts.to
        cc = parts.cc
        bcc = parts.bcc
        showCc = !parts.cc.isEmpty || !parts.bcc.isEmpty
        subject = parts.subject
        // A styled mail has its text as a page too. Kea reads its own page back; any other is left as plain text.
        if let page = parts.html, let rich = MailRichText(html: page) {
            styled = MailRichCodec.attributed(rich, pictures: parts.pictures)
        } else {
            styled = MailRichCodec.attributed(plain: parts.text)
        }
        files = parts.files
        inReplyTo = parts.inReplyTo
        references = parts.references
        answering = out.answering
        // A saved draft has its quoted mail inside `text`. This still says whose mail that is.
        quoteAccount = out.origin
        if out.state == "draft" { savedAt = out.created }
        findSignature()
    }

    var from: MailAccount? { MailModel.shared.account(account) }

    var isEmpty: Bool {
        let own = text.replacingOccurrences(of: signatureIn, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return to.isEmpty && cc.isEmpty && bcc.isEmpty && subject.isEmpty && own.isEmpty && files.isEmpty
    }

    /// The mail as it goes out.
    func outgoing(sendAt: Date, state: String = "waiting") -> MailOutgoing? {
        guard let from else { return nil }
        var rich = MailRichCodec.rich(styled)
        if !quote.isEmpty { rich.append(plain: "\n" + quote) }
        // With no styles the mail goes out as plain text alone, as it always did. With styles it goes out as a
        // small page too, and the plain text says the same for readers who show no styles.
        let plain = rich.isPlain
        let body = plain ? (quote.isEmpty ? text : text + "\n\n" + quote) : rich.plain
        let made = MailDraftCodec.write(from: from.person, to: to, cc: cc, bcc: bcc, subject: subject, text: body, html: plain ? nil : rich.html(),
                                        pictures: plain ? [] : MailRichCodec.pictures(in: styled), files: files,
                                        inReplyTo: inReplyTo, references: references)
        return MailOutgoing(id: id, account: account, sender: from.address, recipients: made.recipients, subject: subject, raw: made.data,
                            sendAt: sendAt, state: state, answering: answering, origin: quoteAccount)
    }

    /// Keeps what is written on this Mac a moment after you stop typing, so closing Kea loses nothing.
    func changed() {
        saver?.cancel()
        saver = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.keepDraft()
        }
    }

    func keepDraft() {
        guard !isEmpty, let out = outgoing(sendAt: .distantFuture, state: "draft") else { return }
        let rich = MailRichCodec.rich(styled)
        let stamp = "\(to)\(cc)\(bcc)\(subject)\(text)\(rich.isPlain ? "" : rich.html())\(files.map(\.id))"
        guard stamp != lastSaved else { return }
        lastSaved = stamp
        MailModel.shared.store.queue(out)
        savedAt = Date()
    }

    func attach(_ url: URL, note: String = "") {
        guard let data = try? Data(contentsOf: url) else {
            AppModel.shared.toast("“\(url.lastPathComponent)” could not be read.")
            return
        }
        guard data.count <= 25 * 1024 * 1024 else {
            AppModel.shared.toast("“\(url.lastPathComponent)” is over 25 MB. Most mail servers refuse that.")
            return
        }
        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        files.append(MailDraftFile(name: url.lastPathComponent, type: type, data: data, note: note))
        changed()
    }
}

/// The message being written, in the reader's place.
struct MailComposerView: View {
    @Bindable var composer: MailComposer
    private let mail = MailModel.shared
    @FocusState private var focus: Field?
    /// Goes up to put the cursor into the mail's text.
    @State private var bodyFocus = 0
    @State private var laterOpen = false
    @State private var later = Date().addingTimeInterval(3600)

    enum Field { case to, cc, bcc, subject }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(composer.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 8)
                if composer.savedAt != nil {
                    Text("Draft saved on this Mac").font(.system(size: 12)).foregroundStyle(.secondary).transition(.opacity)
                }
                Button { close() } label: { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle(tint: .secondary, size: 22, iconSize: 10))
                    .help("Close. What you wrote is kept as a draft (Esc)")
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 28)
            .padding(.top, 20)
            .padding(.bottom, 10)

            field("From") {
                Menu {
                    ForEach(mail.accounts) { account in
                        Button { composer.switchAccount(account.id) } label: {
                            Label(account.name + "  " + account.address, systemImage: Symbol.filled(mail.desk(of: account.id)?.symbol ?? "tray"))
                        }
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: Symbol.filled(mail.desk(of: composer.account)?.symbol ?? "tray")).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        Text(composer.from?.name ?? "").font(.system(size: 13))
                        Text(composer.from?.address ?? "").font(.system(size: 13)).foregroundStyle(.secondary)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .disabled(mail.accounts.count < 2)
                Spacer(minLength: 8)
                if let desk = mail.desk(of: composer.account) {
                    Text("Links in this thread open in the \(desk.name) desk").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            field("To") {
                MailRecipientsField(people: $composer.to, prompt: "", focus: $focus, field: .to, next: { focus = composer.showCc ? .cc : .subject }) { composer.changed() }
                if !composer.showCc {
                    Button("Cc and Bcc") { composer.showCc = true; focus = .cc }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
                        .help("Add people who get a copy")
                }
            }
            if composer.showCc {
                field("Cc") { MailRecipientsField(people: $composer.cc, prompt: "", focus: $focus, field: .cc, next: { focus = .bcc }) { composer.changed() } }
                field("Bcc") { MailRecipientsField(people: $composer.bcc, prompt: "Hidden from the others", focus: $focus, field: .bcc, next: { focus = .subject }) { composer.changed() } }
            }
            field("Subject") {
                TextField("", text: $composer.subject)
                    .textFieldStyle(.plain).font(.system(size: 13))
                    .focused($focus, equals: .subject)
                    .onSubmit { bodyFocus += 1 }
            }

            MailFormatBar(format: composer.format)
                .padding(.horizontal, 28)
                .padding(.top, 10)

            MailBodyEditor(text: $composer.styled, formatter: composer.format, focus: bodyFocus) { files in files.forEach { composer.attach($0) } }
                .padding(.horizontal, 23)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 10) {
                MailWrittenStrip(composer: composer)
                if !composer.quote.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "text.quote").font(.system(size: 11)).foregroundStyle(.secondary)
                        Text("The mail you answer is quoted below your words.").font(.system(size: 12)).foregroundStyle(.secondary)
                        Button("Leave It Out") { composer.quote = ""; composer.changed() }.buttonStyle(BarButtonStyle(small: true)).fixedSize()
                    }
                }
                if !composer.files.isEmpty {
                    MailFlow(spacing: 8) {
                        ForEach(composer.files) { file in
                            HStack(spacing: 12) {
                                Image(systemName: MailBodyFile.symbol(for: file.type, name: file.name)).font(.system(size: 18, weight: .medium)).foregroundStyle(.secondary).frame(width: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(file.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                                    Text((file.note.isEmpty ? "" : file.note + ", ") + MailFormat.size(file.data.count)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .frame(maxWidth: 260, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                                Button("Remove") { composer.files.removeAll { $0.id == file.id }; composer.changed() }.buttonStyle(BarButtonStyle(small: true)).fixedSize().padding(.leading, 6)
                            }
                            .padding(.horizontal, 14).frame(height: 50)
                            .mailBox(radius: 10, lift: 1.3)
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 12)

            // Wide: every control has its own place. Narrower: the less used ones share one menu, so no word is ever cut.
            ViewThatFits(in: .horizontal) {
                bar(.wide)
                bar(.medium)
                bar(.tight)
            }
            .padding(.horizontal, 28)
            .frame(height: 52)
        }
        .onAppear { if composer.to.isEmpty { focus = .to } else { bodyFocus += 1 } }
        .onChange(of: composer.subject) { _, _ in composer.changed() }
        .onChange(of: composer.styled) { _, _ in composer.changed() }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in composer.attach(url) } }
                }
            }
            return true
        }
    }

    private enum BarSize { case wide, medium, tight }

    /// The row of buttons under the mail, at one of three sizes.
    private func bar(_ size: BarSize) -> some View {
        HStack(spacing: 8) {
            MailAttachMenu(composer: composer)
            if size != .tight {
                Button { MailSmart.writeForMe(composer) } label: { Label("Write for Me", systemImage: "sparkle").lineLimit(1) }
                    .buttonStyle(MailBarStyle())
                    .fixedSize()
                    .disabled(composer.writing)
                    .help("Type a few words about what to say, then click: Kea writes it out the way you write.")
            }
            if size == .wide {
                Menu { MailSignatureItems(composer: composer) } label: { MailBarMenuLabel(text: "Signature") }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help("The lines under this mail. Pick one of your saved signatures, or none.")
                Menu { MailRepliesItems(composer: composer) } label: { MailBarMenuLabel(text: "Replies") }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help("Answers you saved, to drop into this mail")
            } else {
                Menu {
                    if size == .tight {
                        Button("Write for Me") { MailSmart.writeForMe(composer) }.disabled(composer.writing)
                    }
                    Menu("Signature") { MailSignatureItems(composer: composer) }
                    Menu("Saved Replies") { MailRepliesItems(composer: composer) }
                    MailRemindItems(composer: composer)
                } label: {
                    MailBarMenuLabel(text: "More")
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Signature, saved replies, and a reminder if nobody answers")
            }
            Spacer(minLength: 8)
            if size == .wide {
                Menu { MailRemindItems(composer: composer) } label: {
                    MailBarMenuLabel(text: MailModel.remindWords(composer.remindDays), minWidth: 150)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Kea tells you if nobody answers this mail in time")
            }
            Menu {
                ForEach(MailSnooze.choices(), id: \.title) { choice in
                    Button(choice.title + "    " + choice.note) { send(at: choice.date) }
                }
                Divider()
                Button("Pick a Date and Time…") { laterOpen = true }
            } label: {
                MailBarMenuLabel(text: "Send Later")
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .disabled(!canSend)
            .popover(isPresented: $laterOpen, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Send it on").font(.system(size: 13, weight: .medium))
                    DatePicker("", selection: $later, in: Date()..., displayedComponents: [.date, .hourAndMinute]).labelsHidden().datePickerStyle(.field)
                    Text("Kea must be open at that time for the mail to go.").font(.system(size: 12)).foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button("Cancel") { laterOpen = false }
                        Button("Send Later") { laterOpen = false; send(at: later) }.keyboardShortcut(.defaultAction)
                    }
                }
                .padding(14)
                .frame(width: 280)
            }
            // The main button comes last.
            Button("Send") { send(at: nil) }
                .buttonStyle(BarButtonStyle(main: true))
                .fixedSize()
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .help(canSend ? "Send (⌘Return). You get \(mail.prefs.undoSeconds) seconds to undo." : "Add someone to send to first")
        }
    }

    private var canSend: Bool { !(composer.to + composer.cc + composer.bcc).isEmpty && composer.from != nil }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(label).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 66, alignment: .leading)
                content()
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 9)
            Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1).padding(.horizontal, 28)
        }
    }

    private func send(at time: Date?) {
        if composer.subject.trimmingCharacters(in: .whitespaces).isEmpty {
            let alert = NSAlert()
            alert.messageText = "Send without a subject?"
            alert.addButton(withTitle: "Send")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { focus = .subject; return }
        }
        let when = time ?? Date().addingTimeInterval(Double(mail.prefs.undoSeconds))
        guard let out = composer.outgoing(sendAt: when) else { return }
        mail.planFollowUp(for: out, days: composer.remindDays)
        mail.send(out, later: time != nil)
    }

    private func close() {
        if composer.isEmpty {
            mail.store.removeOutgoing(id: composer.id)
        } else {
            composer.keepDraft()
            AppModel.shared.toast("Draft saved on this Mac")
        }
        mail.composer = nil
        mail.reload()
    }
}

/// A plain button in the composer's bar: a white box with a hairline, as in the design.
struct MailBarStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(Color.primary.opacity(hovering ? 0.14 : 0.08), in: shape)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

struct MailRecipientsField: View {
    @Binding var people: [MailPerson]
    let prompt: String
    var focus: FocusState<MailComposerView.Field?>.Binding
    let field: MailComposerView.Field
    let next: () -> Void
    let changed: () -> Void
    @State private var typed = ""
    @State private var picked = 0
    private let mail = MailModel.shared

    private var offers: [MailPerson] {
        let text = typed.trimmingCharacters(in: .whitespaces)
        guard text.count >= 1 else { return [] }
        let have = Set(people.map { $0.address.lowercased() })
        return mail.store.people(matching: text, limit: 6).filter { !have.contains($0.address.lowercased()) && !mail.ownAddresses.contains($0.address.lowercased()) }
    }

    var body: some View {
        let offers = offers
        MailFlow(spacing: 5) {
            ForEach(people, id: \.address) { person in
                HStack(spacing: 4) {
                    Text(person.shown).font(.system(size: 13)).lineLimit(1)
                    Button { people.removeAll { $0.address == person.address }; changed() } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("Remove \(person.shown)")
                }
                .padding(.horizontal, 8).frame(height: 22)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .help(person.address)
            }
            TextField(people.isEmpty ? prompt : "", text: $typed)
                .textFieldStyle(.plain).font(.system(size: 13))
                .frame(minWidth: 140)
                .frame(height: 22)
                .focused(focus, equals: field)
                .onSubmit {
                    if offers.indices.contains(picked) { add(offers[picked]) } else if !commit() { next() }
                }
                .onChange(of: typed) { _, new in
                    picked = 0
                    if new.hasSuffix(",") || new.hasSuffix(";") || (new.hasSuffix(" ") && new.contains("@")) { _ = commit() }
                }
                .onKeyPress(.downArrow) { if picked < offers.count - 1 { picked += 1 }; return offers.isEmpty ? .ignored : .handled }
                .onKeyPress(.upArrow) { if picked > 0 { picked -= 1 }; return offers.isEmpty ? .ignored : .handled }
                .onKeyPress(.tab) {
                    if offers.indices.contains(picked) { add(offers[picked]); return .handled }
                    _ = commit()
                    return .ignored
                }
                .onKeyPress(.delete) {
                    guard typed.isEmpty, !people.isEmpty else { return .ignored }
                    people.removeLast()
                    changed()
                    return .handled
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: focus.wrappedValue) { _, now in if now != field { _ = commit() } }
        .overlay(alignment: .topLeading) {
            if !offers.isEmpty, focus.wrappedValue == field {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(offers.enumerated()), id: \.element.address) { index, person in
                        Button { add(person) } label: {
                            HStack(spacing: 8) {
                                Text(person.shown).font(.system(size: 13)).lineLimit(1)
                                if !person.name.isEmpty { Text(person.address).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10).frame(height: 28)
                            .background(index == picked ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(5)
                .frame(width: 340, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                .offset(y: 28)
                .zIndex(10)
            }
        }
        .zIndex(offers.isEmpty ? 0 : 10)
    }

    private func add(_ person: MailPerson) {
        if !people.contains(where: { $0.address.lowercased() == person.address.lowercased() }) { people.append(person) }
        typed = ""
        changed()
    }

    /// Turns what is typed into a person, when it is an address.
    private func commit() -> Bool {
        let text = typed.trimmingCharacters(in: CharacterSet(charactersIn: " ,;"))
        guard !text.isEmpty else { typed = ""; return false }
        let found = MailDraftCodec.people(in: text).filter { $0.address.contains("@") && $0.address.contains(".") }
        guard !found.isEmpty else { return false }
        for person in found { add(person) }
        return true
    }
}

/// The composer's Attach menu: files from this Mac, and things from the browser around it.
struct MailAttachMenu: View {
    let composer: MailComposer
    private let app = AppModel.shared

    var body: some View {
        let tabs = MailBrowserTies.tabs()
        let downloads = MailBrowserTies.recentDownloads()
        let clips = MailBrowserTies.boardItems()
        Menu {
            Button("File from This Mac…") { Self.pickFiles(for: composer) }
            Menu("Recent Downloads") {
                if downloads.isEmpty { Text("No downloads yet") }
                ForEach(downloads, id: \.file) { item in
                    Button(item.name) { composer.attach(item.file, note: item.note) }
                }
            }
            Divider()
            Menu("A Tab as a Link") {
                if tabs.isEmpty { Text("No open pages") }
                ForEach(tabs, id: \.id) { tab in Button(MailBrowserTies.label(tab)) { MailBrowserTies.addLink(of: tab, to: composer) } }
            }
            Menu("A Tab as a PDF") {
                if tabs.isEmpty { Text("No open pages") }
                ForEach(tabs, id: \.id) { tab in Button(MailBrowserTies.label(tab)) { MailBrowserTies.attachPDF(of: tab, to: composer) } }
            }
            Menu("Picture of a Tab") {
                if tabs.isEmpty { Text("No open pages") }
                ForEach(tabs, id: \.id) { tab in Button(MailBrowserTies.label(tab)) { MailBrowserTies.attachPicture(of: tab, to: composer) } }
            }
            Menu("From a Board") {
                if clips.isEmpty { Text("Nothing on your boards yet") }
                ForEach(clips, id: \.id) { clip in Button(MailBrowserTies.label(clip)) { MailBrowserTies.add(clip, to: composer) } }
            }
        } label: {
            HStack(spacing: 5) {
                Text("Attach").font(.system(size: 13, weight: .medium))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 11).frame(height: 26)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Add a file, or something from your tabs, downloads and boards (⇧⌘A)")
    }

    static func pickFiles(for composer: MailComposer) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { composer.attach(url) }
    }
}
