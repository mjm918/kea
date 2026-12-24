import AppKit
import KeaCore

/// Mail's shortcuts. While Mail is on screen they come before the browser's: ⌘R answers a mail and does not
/// reload the page behind it, ⌘N writes a mail and does not open a window.
@MainActor
enum MailKeys {
    struct Key {
        var title: String
        var key: String
        var flags: NSEvent.ModifierFlags
        /// Needs an open conversation.
        var needsThread = false
        /// Works on every picked conversation too.
        var forMany = false
        /// Listed in the Mail menu. The Edit menu already has an Undo and a Select All.
        var inMenu = true
        var run: () -> Void
    }

    private static var mail: MailModel { .shared }

    /// The same list feeds the Mail menu and the key handler, so the two never disagree.
    static let keys: [Key] = [
        Key(title: "New Message", key: "n", flags: .command) { mail.newMessage() },
        Key(title: "Reply", key: "r", flags: .command, needsThread: true) { MailActions.reply(all: false) },
        Key(title: "Reply to All", key: "r", flags: [.command, .shift], needsThread: true) { MailActions.reply(all: true) },
        Key(title: "Forward", key: "j", flags: [.command, .shift], needsThread: true) { MailActions.forward() },
        Key(title: "Archive", key: "a", flags: [.command, .control], needsThread: true, forMany: true) { MailActions.archive() },
        Key(title: "Move to Trash", key: "\u{8}", flags: .command, needsThread: true, forMany: true) { MailActions.trash() },
        Key(title: "Flag", key: "l", flags: [.command, .shift], needsThread: true, forMany: true) { MailActions.flag() },
        Key(title: "Mark as Read or Unread", key: "u", flags: [.command, .option], needsThread: true, forMany: true) { MailActions.toggleRead() },
        Key(title: "Snooze…", key: "z", flags: [.command, .control], needsThread: true) { mail.snoozeAsk += 1 },
        Key(title: "Show Unread Only", key: "u", flags: [.command, .shift]) { mail.unreadOnly.toggle() },
        Key(title: "Search Mail", key: "f", flags: .command) { mail.searchFocus += 1 },
        Key(title: "Get New Mail", key: "n", flags: [.command, .option]) { mail.refresh() },
        Key(title: "Attach a File…", key: "a", flags: [.command, .shift]) { if let composer = mail.composer { MailAttachMenu.pickFiles(for: composer) } },
        Key(title: "Bold", key: "b", flags: .command) { mail.composer?.format.toggle(.bold) },
        Key(title: "Italic", key: "i", flags: .command) { mail.composer?.format.toggle(.italic) },
        Key(title: "Underline", key: "u", flags: .command) { mail.composer?.format.toggle(.underline) },
        Key(title: "Add a Link…", key: "k", flags: .command) { mail.composer?.format.askLink() },
        Key(title: "Undo Send", key: "z", flags: [.command, .shift]) { mail.undoSend() },
        Key(title: "Undo", key: "z", flags: .command, inMenu: false) { mail.undoDone() },
        Key(title: "Select All Conversations", key: "a", flags: .command, inMenu: false) { mail.selectAll() },
    ]

    static func usable(_ key: Key) -> Bool {
        guard mail.adding == nil else { return false }
        switch key.title {
        case "Attach a File…": return mail.composer != nil
        // Styles are for the text of the mail: they work while the cursor is in it.
        case "Bold", "Italic", "Underline", "Add a Link…": return mail.composer?.format.editing == true
        case "Undo Send": return mail.undoable != nil
        case "Undo": return mail.done != nil
        case "Select All Conversations": return mail.composer == nil && !mail.threads.isEmpty
        case "New Message", "Search Mail", "Get New Mail", "Show Unread Only": return true
        default:
            if key.forMany, !mail.selection.isEmpty { return true }
            // Answering is for one conversation.
            return mail.composer == nil && (!key.needsThread || (mail.openThread != nil && mail.selection.isEmpty))
        }
    }

    private static func typing(in window: NSWindow?) -> Bool {
        window?.firstResponder is NSTextView
    }

    /// Gives back nil when the key was Mail's.
    static func handle(_ event: NSEvent, browser: BrowserModel) -> NSEvent? {
        guard browser.inMail, event.type == .keyDown, !browser.commandBarOpen else { return event }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.contains(.command) else { return event }
        let typed = event.keyCode == 51 ? "\u{8}" : (event.charactersIgnoringModifiers ?? "").lowercased()
        // ⌘W closes what is on top: the mail being written (kept as a draft), or Mail itself.
        if flags == .command, typed == "w" {
            if mail.adding != nil { return event }
            if !MailActions.closeFront() { browser.leaveMail() }
            return nil
        }
        guard let key = keys.first(where: { $0.key == typed && $0.flags == flags }) else { return event }
        // In a text box ⌘⌫ deletes to the start of the line and ⇧⌘Z is redo: those stay the box's.
        if typing(in: event.window), key.title == "Move to Trash" || (key.title == "Undo Send" && mail.undoable == nil) { return event }
        // So do ⌘Z and ⌘A while you type, and ⌘Z when Mail has nothing to take back.
        if !key.inMenu, typing(in: event.window) || (key.title == "Undo" && mail.done == nil) { return event }
        if usable(key) { key.run() }
        // Used or not, the key never falls through to the page hidden behind Mail.
        return nil
    }

    /// The Mail menu: every shortcut in one place. Its items work only while Mail is on screen.
    static func menu(inMail: @escaping @MainActor () -> Bool, show: @escaping @MainActor () -> Void) -> NSMenu {
        let menu = NSMenu(title: "Mail")
        let open = BlockMenuItem("Show Mail", key: "") { show() }
        open.check = { item in
            item.title = inMail() ? "Leave Mail" : "Show Mail"
            return MailModel.shared.enabled
        }
        menu.addItem(open)
        menu.addItem(.separator())
        for (index, key) in keys.enumerated() where key.inMenu {
            if [1, 4, 9, 12, 13, 17].contains(index) { menu.addItem(.separator()) }
            let item = BlockMenuItem(key.title, key: key.key, flags: key.flags) { key.run() }
            item.check = { item in
                if key.title == "Flag" { item.title = MailModel.shared.openThread?.flagged == true ? "Remove the Flag" : "Flag" }
                return inMail() && usable(key)
            }
            menu.addItem(item)
        }
        return menu
    }
}
