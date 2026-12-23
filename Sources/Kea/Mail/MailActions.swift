import AppKit
import KeaCore
import SwiftUI
import UniformTypeIdentifiers

/// Turns what the composer holds into a mail's source, and a waiting mail's source back into what the
/// composer shows.
enum MailDraftCodec {
    struct Parts {
        var to: [MailPerson] = []
        var cc: [MailPerson] = []
        var bcc: [MailPerson] = []
        var subject = ""
        var text = ""
        var files: [MailDraftFile] = []
        var inReplyTo = ""
        var references: [String] = []
    }

    static func address(_ person: MailPerson) -> MailAddress { MailAddress(name: person.name, address: person.address) }
    static func person(_ address: MailAddress) -> MailPerson { MailPerson(name: address.name, address: address.address) }

    static func write(from: MailPerson, to: [MailPerson], cc: [MailPerson], bcc: [MailPerson], subject: String, text: String,
                      files: [MailDraftFile], inReplyTo: String, references: [String]) -> (data: Data, recipients: [String]) {
        var draft = MIMEDraft(from: address(from), to: to.map(address), cc: cc.map(address), bcc: bcc.map(address), subject: subject,
                              text: text.replacingOccurrences(of: "\r\n", with: "\n"),
                              attachments: files.map { MIMEDraftAttachment(name: $0.name, type: $0.type, data: $0.data) },
                              inReplyTo: inReplyTo.isEmpty ? nil : inReplyTo, references: references)
        draft.stampMessageID()
        return (draft.data(), draft.recipients)
    }

    /// Reads a waiting mail back. The hidden readers (Bcc) are not in its source, only in the list it goes to.
    static func read(_ out: MailOutgoing) -> Parts {
        let message = MIMEMessage.parse(out.raw)
        var parts = Parts()
        parts.to = message.to.map(person)
        parts.cc = message.cc.map(person)
        let shown = Set((message.to + message.cc).map(\.key))
        parts.bcc = out.recipients.filter { !shown.contains($0.lowercased()) }.map { MailPerson(address: $0) }
        parts.subject = message.subject
        parts.text = message.text
        parts.files = message.attachments.map { MailDraftFile(name: $0.name, type: $0.contentType, data: $0.data) }
        parts.inReplyTo = message.inReplyTo ?? ""
        parts.references = message.references
        return parts
    }

    /// The addresses in typed or pasted text: "Ana <ana@x.example>, bo@y.example".
    static func people(in text: String) -> [MailPerson] {
        MailAddress.parseList(text).map(person)
    }
}

/// What the buttons, menus and shortcuts of Mail do.
@MainActor
enum MailActions {
    private static var mail: MailModel { .shared }
    private static var app: AppModel { .shared }

    // MARK: The open conversation

    /// The mail an answer goes to: the newest one someone else wrote, else the newest.
    static func target() -> MailRow? { mail.messages.last { !$0.mine } ?? mail.messages.last }

    static func reply(all: Bool) {
        guard let message = target() else { return }
        reply(all: all, to: message)
    }

    static func forward() {
        guard let message = mail.messages.last else { return }
        forward(message)
    }

    // These are about every picked conversation, or the open one when none is picked.
    static func archive() { mail.file(mail.actingRows.filter { $0.latest.role == "inbox" }, to: "archive") }
    static func trash() { mail.trash(mail.actingRows) }
    static func flag() {
        let rows = mail.actingRows
        mail.setFlag(!rows.allSatisfy(\.flagged), rows: rows)
    }
    static func toggleRead() {
        let rows = mail.actingRows
        mail.setRead(rows.contains { $0.unread > 0 }, rows: rows)
    }

    // MARK: Writing

    private static func parsed(_ message: MailRow) -> MIMEMessage? {
        mail.store.raw(id: message.id).map(MIMEMessage.parse)
    }

    static func reply(all: Bool, to message: MailRow, text: String = "") {
        guard let composer = replyComposer(all: all, to: message, text: text) else { return }
        mail.compose(composer)
    }

    /// An answer to a mail, ready in a composer. The old mail is kept apart as a quote, so the writing
    /// space stays clean.
    static func replyComposer(all: Bool, to message: MailRow, text: String) -> MailComposer? {
        guard let account = mail.account(message.account) else { return nil }
        let composer: MailComposer
        if let old = parsed(message) {
            let draft = MIMEDraft.reply(to: old, from: MailDraftCodec.address(account.person), all: all, text: "")
            composer = MailComposer(account: account.id, to: draft.to.map(MailDraftCodec.person), subject: draft.subject, text: text)
            composer.cc = draft.cc.map(MailDraftCodec.person)
            composer.quote = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
            composer.inReplyTo = draft.inReplyTo ?? ""
            composer.references = draft.references
        } else {
            // The mail's text is not on this Mac: answer from what the list knows.
            let to = message.replyTo.isEmpty ? message.from : MailPerson(address: message.replyTo)
            composer = MailComposer(account: account.id, to: [to], subject: MailThreading.replySubject(message.subject), text: text)
            if all {
                let own = Set(mail.ownAddresses)
                composer.cc = (message.to + message.cc).filter { !own.contains($0.address.lowercased()) && $0.address.lowercased() != to.address.lowercased() }
            }
            composer.inReplyTo = message.messageID
            composer.references = message.references + (message.messageID.isEmpty ? [] : [message.messageID])
        }
        composer.showCc = !composer.cc.isEmpty
        composer.title = all && !composer.cc.isEmpty ? "Reply to All" : "Reply"
        composer.answering = message.id
        composer.quoteAccount = message.account
        return composer
    }

    static func forward(_ message: MailRow) {
        guard let account = mail.account(message.account) else { return }
        guard let old = parsed(message) else {
            app.toast("This mail is not on this Mac yet, so it cannot be forwarded now.")
            return
        }
        let draft = MIMEDraft.forward(old, from: MailDraftCodec.address(account.person), text: "")
        let composer = MailComposer(account: account.id, subject: draft.subject)
        composer.quote = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        composer.files = draft.attachments.map { MailDraftFile(name: $0.name, type: $0.type, data: $0.data, note: "From the mail") }
        composer.quoteAccount = message.account
        composer.title = "Forward"
        mail.compose(composer)
    }

    /// Sends a short answer typed under a conversation, without opening the composer.
    static func sendReply(to message: MailRow, text: String, keepingComposer: Bool = false) {
        guard let composer = replyComposer(all: false, to: message, text: text) else { return }
        guard let out = composer.outgoing(sendAt: Date().addingTimeInterval(Double(mail.prefs.undoSeconds))) else { return }
        mail.send(out, later: false, keepingComposer: keepingComposer)
    }

    /// A mailto: link, from a mail or from a web page.
    static func write(mailto url: URL, from account: String? = nil) {
        guard url.scheme?.lowercased() == "mailto" else { return }
        let text = String(url.absoluteString.dropFirst("mailto:".count))
        let parts = text.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var to = MailDraftCodec.people(in: String(parts.first ?? "").removingPercentEncoding ?? "")
        var cc: [MailPerson] = [], bcc: [MailPerson] = []
        var subject = "", body = ""
        if parts.count > 1 {
            for pair in parts[1].split(separator: "&") {
                let both = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard both.count == 2 else { continue }
                let value = String(both[1]).replacingOccurrences(of: "+", with: "%20").removingPercentEncoding ?? ""
                switch both[0].lowercased() {
                case "to": to += MailDraftCodec.people(in: value)
                case "cc": cc += MailDraftCodec.people(in: value)
                case "bcc": bcc += MailDraftCodec.people(in: value)
                case "subject": subject = String(value.prefix(400))
                case "body": body = String(value.prefix(20_000))
                default: break   // A link may not add files or other headers.
                }
            }
        }
        guard !mail.accounts.isEmpty else {
            app.browser.showMail()
            mail.adding = MailAddModel()
            return
        }
        app.browser.showMail()
        let from = account ?? mail.accounts.first { $0.deskID == app.browser.desk.id }?.id ?? mail.accounts[0].id
        let composer = MailComposer(account: from, to: to, subject: subject, text: body)
        composer.cc = cc
        composer.bcc = bcc
        composer.showCc = !cc.isEmpty || !bcc.isEmpty
        mail.compose(composer)
    }

    static func editSignature(_ composer: MailComposer) {
        guard let account = composer.from else { return }
        let alert = NSAlert()
        alert.messageText = "Signature for \(account.name)"
        alert.informativeText = "These lines go under every new mail from \(account.address)."
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 90))
        field.string = account.signature
        field.font = .systemFont(ofSize: 13)
        field.isRichText = false
        let scroll = NSScrollView(frame: field.frame)
        scroll.documentView = field
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let old = account.signature
        var changed = account
        changed.signature = field.string.trimmingCharacters(in: .whitespacesAndNewlines)
        mail.update(changed)
        // The open mail gets the new lines in place of the old ones.
        if !old.isEmpty, composer.text.contains(old) {
            composer.text = composer.text.replacingOccurrences(of: old, with: changed.signature)
        } else if !changed.signature.isEmpty, !composer.text.contains(changed.signature) {
            composer.text += "\n\n" + changed.signature
        }
    }

    // MARK: Mailing lists

    static func unsubscribe(_ unsubscribe: MailUnsubscribe, message: MailRow) {
        if unsubscribe.oneClick, let request = unsubscribe.oneClickRequest() {
            let alert = NSAlert()
            alert.messageText = "Stop mail from \(message.from.shown)?"
            alert.informativeText = "Kea tells the list to take \(mail.account(message.account)?.address ?? "you") off. Its page is not opened."
            alert.addButton(withTitle: "Unsubscribe")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            Task {
                do {
                    let (_, response) = try await MailQuietWeb.session.data(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    app.toast((200..<400).contains(status) ? "Asked \(message.from.shown) to stop. It can take a few days." : "The list answered \(status). Try its own page: right-click the mail.")
                } catch {
                    app.toast("The list could not be reached: \(error.localizedDescription)")
                }
            }
        } else if let link = unsubscribe.links.first {
            MailLinkOpener.open(link, account: message.account)
        } else if let mailto = unsubscribe.mailto {
            write(mailto: mailto, from: message.account)
        }
    }

    // MARK: Files in a mail

    /// Kinds Kea shows in a tab as they are.
    private static let pageKinds: Set<String> = ["pdf", "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "txt", "md", "csv", "json", "log",
                                                 "mp3", "m4a", "wav", "mp4", "mov", "m4v"]
    /// Kinds that can run code or lead somewhere else when opened. They are only ever saved, on request.
    private static let riskyKinds: Set<String> = ["html", "htm", "xhtml", "shtml", "svg", "xml", "js", "mjs", "webloc", "inetloc", "url", "app", "command",
                                                  "sh", "zsh", "bash", "py", "rb", "pl", "php", "jar", "pkg", "mpkg", "dmg", "scpt", "applescript", "workflow",
                                                  "action", "terminal", "tool", "exe", "bat", "cmd", "vbs", "ps1", "lnk", "scr", "hta", "mobileconfig", "prefpane"]

    /// A name from a mail, made safe to use as a file name on this Mac.
    static func safeName(_ name: String) -> String {
        var clean = (name as NSString).lastPathComponent
        clean = String(clean.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F && !"/:\\".unicodeScalars.contains($0) })
        clean = clean.trimmingCharacters(in: .whitespaces)
        while clean.hasPrefix(".") { clean.removeFirst() }
        if clean.count > 120 {
            let ext = (clean as NSString).pathExtension
            clean = String(clean.prefix(110)) + (ext.isEmpty || ext.count > 8 ? "" : "." + ext)
        }
        return clean.isEmpty ? "attachment" : clean
    }

    private static func data(of file: MailBodyFile, message: MailRow) -> Data? {
        guard let old = parsed(message) else { return nil }
        let all = old.attachments
        return (all.indices.contains(file.index) && all[file.index].name == file.rawName ? all[file.index] : all.first { $0.name == file.rawName })?.data
    }

    /// Marks a file as having come from a mail, so macOS checks it before it opens.
    private static func mark(_ url: URL, from message: MailRow) {
        let info: [String: Any] = [
            kLSQuarantineAgentNameKey as String: "Kea",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment as String,
        ]
        try? (url as NSURL).setResourceValue(info, forKey: .quarantinePropertiesKey)
    }

    private static var openFolder: URL { app.supportDir.appendingPathComponent("Mail/open", isDirectory: true) }

    /// Files opened from mail are copies. They are thrown away when Kea starts.
    static func clearOpened() {
        try? FileManager.default.removeItem(at: openFolder)
    }

    private static func write(_ file: MailBodyFile, message: MailRow, to folder: URL, unique: Bool) -> URL? {
        guard let data = data(of: file, message: message) else {
            app.toast("“\(file.name)” is not on this Mac yet.")
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var target = folder.appendingPathComponent(safeName(file.rawName))
            if unique {
                let base = target.deletingPathExtension().lastPathComponent, ext = target.pathExtension
                var n = 2
                while FileManager.default.fileExists(atPath: target.path) {
                    target = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
                    n += 1
                }
            }
            try data.write(to: target, options: .atomic)
            mark(target, from: message)
            return target
        } catch {
            app.toast("“\(file.name)” could not be saved: \(error.localizedDescription)")
            return nil
        }
    }

    /// Opens a file from a mail in a tab of the account's desk: a PDF in the editor, a picture or a text as
    /// a page, other documents with Quick Look. Files that can run code are never opened.
    static func open(_ file: MailBodyFile, message: MailRow) {
        let ext = (safeName(file.rawName) as NSString).pathExtension.lowercased()
        guard !riskyKinds.contains(ext) else {
            app.toast("Kea does not open “\(file.name)” from mail: a file like this can run code. Right-click it to save it.")
            return
        }
        let folder = openFolder.appendingPathComponent("\(message.id)-\(file.index)", isDirectory: true)
        guard let copy = write(file, message: message, to: folder, unique: false) else { return }
        let browser = app.browser
        let desk = mail.desk(of: message.account)
        if let desk, desk.id != browser.desk.id { browser.switchDesk(desk) }
        if pageKinds.contains(ext) {
            if ext == "pdf" { MailBrowserTies.cameFrom(message, file: copy) }
            browser.newTab(url: copy, in: desk)
        } else {
            browser.newTab(in: desk).showFile(copy)
        }
    }

    static func save(_ file: MailBodyFile, message: MailRow) {
        guard let saved = write(file, message: message, to: Downloads.shared.folder, unique: true) else { return }
        app.toast("Saved “\(saved.lastPathComponent)” to \(Downloads.shared.folder.lastPathComponent)")
    }

    /// The whole mail as an .eml file, for keeping or for another mail app.
    static func saveSource(_ message: MailRow) {
        guard let raw = mail.store.raw(id: message.id) else {
            app.toast("This mail is not on this Mac yet.")
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeName(message.subject.isEmpty ? "Mail" : message.subject) + ".eml"
        panel.allowedContentTypes = [UTType(filenameExtension: "eml") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try raw.write(to: url, options: .atomic) } catch { app.toast("The mail could not be saved: \(error.localizedDescription)") }
    }

    /// Dragging a file out of a mail: to the Finder, to a tab, to another app.
    static func dragItem(_ file: MailBodyFile, message: MailRow) -> NSItemProvider {
        let folder = openFolder.appendingPathComponent("\(message.id)-\(file.index)", isDirectory: true)
        guard let copy = write(file, message: message, to: folder, unique: false) else { return NSItemProvider() }
        return NSItemProvider(contentsOf: copy) ?? NSItemProvider()
    }
}

/// Web requests Kea makes for mail by itself (a one-click unsubscribe): no cookies, no sign-ins, nothing kept.
enum MailQuietWeb {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()
}
