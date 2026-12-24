import AppKit
import KeaCore
import SwiftUI

/// Lines that go under a mail: a name, a job, a phone number. Several can be kept, each with its own styles.
struct MailSignature: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    /// The signature as plain text.
    var text = ""
    /// The signature as Kea's own small page, when something in it is styled.
    var page: String?
    /// The pictures in it, such as a logo.
    var pictures: [MailPicture] = []

    init(name: String, rich: MailRichText = MailRichText(plain: ""), pictures: [MailPicture] = []) {
        self.name = name
        set(rich, pictures: pictures)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        page = try c.decodeIfPresent(String.self, forKey: .page)
        pictures = ((try? c.decodeIfPresent([MailPicture].self, forKey: .pictures)) ?? nil) ?? []
    }

    /// The signature with its styles. A page Kea cannot read back is left as its plain text.
    var rich: MailRichText { page.flatMap { MailRichText(html: $0) } ?? MailRichText(plain: text) }

    /// The signature as the text view holds it.
    @MainActor var styled: NSAttributedString { MailRichCodec.attributed(rich, pictures: pictures) }

    mutating func set(_ rich: MailRichText, pictures all: [MailPicture] = []) {
        // The empty lines above and below are not part of it.
        var paragraphs = rich.paragraphs
        func empty(_ paragraph: MailRichText.Paragraph) -> Bool {
            paragraph.list == .none && paragraph.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        while let first = paragraphs.first, empty(first) { paragraphs.removeFirst() }
        while let last = paragraphs.last, empty(last) { paragraphs.removeLast() }
        let kept = MailRichText(paragraphs)
        text = kept.plain
        page = kept.isPlain ? nil : kept.html()
        let used = Set(kept.pictures.map(\.id))
        pictures = all.filter { used.contains($0.id) }
    }

    var title: String { name.trimmingCharacters(in: .whitespaces).isEmpty ? "Untitled" : name }

    var firstLine: String { text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "" }
}

extension MailModel {
    func signature(_ id: String?) -> MailSignature? {
        guard let id, !id.isEmpty else { return nil }
        return prefs.signatures.first { $0.id == id }
    }

    /// The signature a new mail from this account starts with.
    func signature(for account: String) -> MailSignature? { signature(prefs.signatureOf[account]) }

    /// Before there were saved signatures each account had a few plain lines of its own. They become saved
    /// signatures, once for each account.
    func moveOldSignatures() {
        var next = prefs
        for account in accounts where !next.signaturesMoved.contains(account.id) {
            next.signaturesMoved.append(account.id)
            let lines = account.signature.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lines.isEmpty, next.signatureOf[account.id] == nil else { continue }
            if let same = next.signatures.first(where: { $0.page == nil && $0.text == lines }) {
                next.signatureOf[account.id] = same.id
            } else {
                let made = MailSignature(name: account.name, rich: MailRichText(plain: lines))
                next.signatures.append(made)
                next.signatureOf[account.id] = made.id
            }
        }
        if next != prefs { prefs = next }
    }

    /// The accounts that start their mail with this signature, by name.
    func accounts(using signature: String) -> [String] {
        accounts.filter { prefs.signatureOf[$0.id] == signature }.map(\.name)
    }

    func removeSignature(_ id: String) {
        var next = prefs
        next.signatures.removeAll { $0.id == id }
        next.signatureOf = next.signatureOf.filter { $0.value != id }
        prefs = next
    }
}

extension MailComposer {
    /// Puts a saved signature under the mail, in place of the one that is there. Nil takes the signature off.
    func useSignature(_ next: MailSignature?) {
        let body = NSMutableAttributedString(attributedString: styled)
        let string = body.string as NSString
        let lines = next.map(\.styled).flatMap { $0.length > 0 ? $0 : nil }
        let old = signatureIn.isEmpty ? NSRange(location: NSNotFound, length: 0) : string.range(of: signatureIn, options: .backwards)
        if old.location != NSNotFound {
            if let lines {
                body.replaceCharacters(in: old, with: lines)
            } else {
                // The empty lines over it go with it.
                var start = old.location
                while start > 0, MailRichCodec.isBreak(string.character(at: start - 1)) { start -= 1 }
                body.deleteCharacters(in: NSRange(location: start, length: NSMaxRange(old) - start))
            }
        } else if let lines {
            // Under what is written, with an empty line between.
            var end = body.length
            while end > 0, MailRichCodec.isBreak(string.character(at: end - 1)) { end -= 1 }
            body.deleteCharacters(in: NSRange(location: end, length: body.length - end))
            body.append(MailRichCodec.attributed(plain: "\n\n"))
            body.append(lines)
        }
        styled = body
        signature = lines == nil ? nil : next?.id
        signatureIn = lines?.string ?? ""
        changed()
    }

    /// The mail goes out from another account. It takes that account's signature, unless you picked one by hand.
    func switchAccount(_ next: String) {
        guard next != account else { return }
        let mail = MailModel.shared
        let wasTheirs = signature == mail.signature(for: account)?.id
        account = next
        if wasTheirs, mail.signature(for: next)?.id != signature { useSignature(mail.signature(for: next)) }
        changed()
    }

    /// Which saved signature a mail opened again carries, told by its words.
    func findSignature() {
        let mail = MailModel.shared
        var known = mail.prefs.signatures
        if let first = mail.signature(for: account) {
            known.removeAll { $0.id == first.id }
            known.insert(first, at: 0)
        }
        let string = styled.string
        for candidate in known {
            let lines = candidate.styled.string
            if !lines.isEmpty, string.contains(lines) {
                signature = candidate.id
                signatureIn = lines
                return
            }
        }
    }
}

/// What the Signature menu in a mail holds: the saved signatures, to pick the one for this mail.
struct MailSignatureItems: View {
    let composer: MailComposer
    private let mail = MailModel.shared

    var body: some View {
        Picker("Signature", selection: Binding(get: { mail.signature(composer.signature)?.id ?? "" },
                                               set: { composer.useSignature(mail.signature($0)) })) {
            Text("None").tag("")
            ForEach(mail.prefs.signatures) { Text($0.title).tag($0.id) }
        }
        .pickerStyle(.inline)
        Divider()
        Button(mail.prefs.signatures.isEmpty ? "Make a Signature…" : "Edit Signatures…") {
            (NSApp.delegate as? AppDelegate)?.showSettings(pane: "mail")
        }
    }
}

/// Settings › Mail: the saved signatures. Click one to change it.
struct MailSignaturesSettings: View {
    @Bindable private var mail = MailModel.shared
    @State private var open: String?

    var body: some View {
        Section {
            ForEach(mail.prefs.signatures) { signature in
                Button { open = open == signature.id ? nil : signature.id } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "signature").foregroundStyle(.secondary).frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(signature.title).fontWeight(open == signature.id ? .semibold : .regular)
                            Text(signature.firstLine.isEmpty ? "Empty" : signature.firstLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(usedBy(signature)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(open == signature.id ? Color.primary.opacity(0.07) : nil)
                if open == signature.id { MailSignatureEditor(id: signature.id) }
            }
            HStack(spacing: 2) {
                Button { add() } label: { Image(systemName: "plus") }
                    .help("Make a new signature")
                Button { remove() } label: { Image(systemName: "minus") }
                    .disabled(open == nil)
                    .help("Remove the picked signature")
                Spacer()
                if mail.prefs.signatures.isEmpty { Text("None yet").foregroundStyle(.secondary) }
            }
            .buttonStyle(IconButtonStyle(tint: .primary, size: 22, iconSize: 12))
            .onAppear {
                #if DEBUG
                if let name = DebugState.mailSignatureOpen { open = mail.prefs.signatures.first { $0.name == name }?.id }
                #endif
            }
        } header: {
            Text("Signatures")
        } footer: {
            Text("Lines that go under your mail, with any font and style, and a picture such as a logo. Each account starts its mail with the one picked for it under Accounts. In a mail, pick another under Signature.")
        }
    }

    private func usedBy(_ signature: MailSignature) -> String {
        let names = mail.accounts(using: signature.id)
        return names.isEmpty ? "" : "For " + names.joined(separator: ", ")
    }

    private func add() {
        var number = mail.prefs.signatures.count + 1
        while mail.prefs.signatures.contains(where: { $0.name == "Signature \(number)" }) { number += 1 }
        let made = MailSignature(name: mail.prefs.signatures.isEmpty ? "Signature" : "Signature \(number)")
        mail.prefs.signatures.append(made)
        open = made.id
    }

    private func remove() {
        guard let signature = mail.signature(open) else { return }
        if !signature.text.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Remove the signature “\(signature.title)”?"
            let names = mail.accounts(using: signature.id)
            alert.informativeText = names.isEmpty ? "Mail you already wrote keeps it."
                : "New mail from \(names.joined(separator: " and ")) will start with no signature. Mail you already wrote keeps it."
            alert.addButton(withTitle: "Remove")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        open = nil
        mail.removeSignature(signature.id)
    }
}

/// One saved signature being changed: its name, and its lines with the same styles a mail has.
struct MailSignatureEditor: View {
    let id: String
    @Bindable private var mail = MailModel.shared
    @State private var format = MailFormatter()
    @State private var styled = NSAttributedString()
    @State private var loaded = false
    @State private var waiting: NSAttributedString?
    @State private var saver: Task<Void, Never>?

    var body: some View {
        LabeledContent("Name") {
            TextField("", text: Binding(get: { mail.signature(id)?.name ?? "" }, set: { name in change { $0.name = name } }))
                .textFieldStyle(.roundedBorder).frame(width: 300)
        }
        VStack(alignment: .leading, spacing: 8) {
            MailFormatBar(format: format, pictures: true)
            MailBodyEditor(text: $styled, formatter: format, focus: 0) { files in files.forEach { format.addPicture($0) } }
                .frame(height: 120)
                .padding(.horizontal, 6).padding(.vertical, 6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
        }
        .onAppear {
            #if DEBUG
            DebugState.mailSignatureFormat = format
            #endif
            guard !loaded else { return }
            loaded = true
            styled = mail.signature(id)?.styled ?? NSAttributedString()
        }
        .onChange(of: styled) { _, now in
            guard loaded else { return }
            // Saved a moment after the last change, not on every letter: a signature with a logo is not small.
            waiting = now
            saver?.cancel()
            saver = Task {
                try? await Task.sleep(for: .milliseconds(350))
                if !Task.isCancelled { save() }
            }
        }
        .onDisappear { save() }
    }

    private func save() {
        guard let now = waiting else { return }
        waiting = nil
        saver?.cancel()
        change { $0.set(MailRichCodec.rich(now), pictures: MailRichCodec.pictures(in: now)) }
    }

    private func change(_ edit: (inout MailSignature) -> Void) {
        guard let index = mail.prefs.signatures.firstIndex(where: { $0.id == id }) else { return }
        var next = mail.prefs.signatures[index]
        edit(&next)
        if next != mail.prefs.signatures[index] { mail.prefs.signatures[index] = next }
    }
}
