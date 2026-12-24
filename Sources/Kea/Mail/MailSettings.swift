import AppKit
import KeaCore
import SwiftUI

/// Settings › Mail: the accounts, what stays private, and the sign-in apps for providers that need one.
struct MailPane: View {
    @Bindable private var mail = MailModel.shared
    private let app = AppModel.shared
    @State private var picked: String?
    @State private var googleSecret = MailSignIns.googleSecret

    var body: some View {
        Form {
            Section {
                if mail.accounts.isEmpty {
                    Text("No mail accounts yet. Add one with the + below.").foregroundStyle(.secondary)
                }
                ForEach(mail.accounts) { account in
                    Button { picked = picked == account.id ? nil : account.id } label: {
                        HStack(spacing: 10) {
                            Image(systemName: Symbol.filled(mail.desk(of: account.id)?.symbol ?? "tray")).frame(width: 20).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(account.name)
                                Text(account.address).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(how(account)).font(.caption).foregroundStyle(.secondary)
                            Text(mail.desk(of: account.id).map { "Opens links in \($0.name)" } ?? "No desk").font(.caption).foregroundStyle(.secondary)
                                .frame(width: 150, alignment: .leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(picked == account.id ? Color.primary.opacity(0.07) : nil)
                    if picked == account.id { details(account) }
                }
                HStack(spacing: 2) {
                    Button { add() } label: { Image(systemName: "plus") }
                        .help("Add a mail account")
                    Button { remove() } label: { Image(systemName: "minus") }
                        .disabled(picked == nil)
                        .help("Remove the picked account from Kea. Its mail stays on the server.")
                    Spacer()
                }
                .buttonStyle(IconButtonStyle(tint: .primary, size: 22, iconSize: 12))
            } header: {
                Text("Accounts")
            } footer: {
                Text("Click an account to change its name, desk, signature and servers. Passwords and sign-in keys are in the Mac’s Keychain, not in a file.")
            }

            Section {
                Toggle(isOn: $mail.prefs.blockRemote) {
                    Text("Block remote pictures and trackers")
                    Text("Senders cannot see when you open a mail. You can show the pictures of one mail, or always for a sender.")
                }
                Picker(selection: $mail.prefs.smartOnMac) {
                    Text("On This Mac").tag(true)
                    Text("Off").tag(false)
                } label: {
                    Text("Summaries, sorting and quick replies")
                    Text(app.onDevice.ready ? "Made by the Mac’s own model. Mail text does not leave this Mac, unless you say so for an account."
                         : "Needs Apple Intelligence, which is off on this Mac. Until then Kea sorts by simple rules.")
                }
                LabeledContent {
                    Button("Sort Again") { mail.sortAgain() }
                        .disabled(!mail.prefs.smartOnMac)
                        .help("A model reads your mail once more, the newest first. What you sorted by hand stays where it is.")
                } label: {
                    Text("Sorting")
                    Text(mail.sortLeft > 0 ? "A model is reading your mail: \(mail.sortLeft.formatted()) to go. The newest is read first."
                         : mail.sortHeld > 0 ? mail.sortWho + " Older mail is read when the Mac is on power." : mail.sortWho)
                }
                LabeledContent {
                    Text(mail.lockProblem == nil ? "Locked" : "Not open").foregroundStyle(.secondary)
                } label: {
                    Text("Mail saved on this Mac")
                    Text("Sealed with a key from the Mac’s Keychain. Other apps find no mail text in Kea’s files.")
                }
                Toggle(isOn: $mail.prefs.keepsOldMail) {
                    Text("Fetch old mail too")
                    Text(mail.oldLine)
                }
                .onChange(of: mail.prefs.keepsOldMail) { _, _ in mail.oldSwitched() }
                .onAppear {
                    mail.oldCount()
                    #if DEBUG
                    // A test opens one account's details, for a picture of them.
                    if let name = DebugState.mailAccountOpen { picked = mail.accounts.first { $0.name == name }?.id }
                    #endif
                }
                LabeledContent {
                    Text(claudeNote).foregroundStyle(.secondary)
                } label: {
                    Text("Long threads and Ask")
                    Text("Uses a bigger model from Settings › AI when a mail is too long for the Mac’s model. You turn it on for each account above.")
                }
                Toggle(isOn: $mail.prefs.fillCodes) {
                    Text("Fill sign-in codes from mail")
                    Text("Only on the site the code came from.")
                }
                Toggle(isOn: $mail.prefs.trashUsedCodes) {
                    Text("Move a code mail to Trash after its code is used")
                }
                .disabled(!mail.prefs.fillCodes)
                Picker(selection: $mail.prefs.agents) {
                    Text("Ask First").tag("ask")
                    Text("Never").tag("never")
                } label: {
                    Text("Agents and routines")
                    Text("After your yes they can read and draft for 15 minutes. Sending always waits for your click.")
                }
            } header: {
                Text("Private by default")
            }

            MailSenderRules()
            MailRulesSettings()
            MailRepliesSettings()

            Section {
                Picker(selection: $mail.prefs.tellAbout) {
                    Text("People and Codes").tag("people")
                    Text("All Mail").tag("all")
                    Text("Nothing").tag("nothing")
                } label: {
                    Text("Tell me about")
                    Text(tellNote)
                }
                Picker(selection: $mail.prefs.whenBehind) {
                    Text("Dock Letter and Banner").tag("banner")
                    Text("Dock Letter Only").tag("dock")
                    Text("Nothing").tag("nothing")
                } label: {
                    Text("When Kea is behind")
                    Text("Kea’s icon in the Dock picks up a letter with the number of new mails. Mail that lands together shares one banner.")
                }
                .disabled(mail.prefs.tellAbout == "nothing")
                Picker(selection: $mail.prefs.whenFront) {
                    Text("Card Under the Mail Button").tag("card")
                    Text("Number Only").tag("number")
                } label: {
                    Text("When Kea is in front")
                    Text("No Mac banner then. The card leaves by itself after 5 seconds.")
                }
                .disabled(mail.prefs.tellAbout == "nothing")
                Toggle(isOn: $mail.prefs.morningBrief) {
                    Text("Morning card")
                    Text("A short card over your inbox each morning: what came in overnight and what waits for you. Counted on this Mac. No banner, no sound.")
                }
                .onChange(of: mail.prefs.morningBrief) { _, _ in mail.refreshBrief() }
                Picker(selection: $mail.prefs.sound) {
                    Text("None").tag("")
                    Divider()
                    ForEach(MailNotices.sounds, id: \.self) { Text($0).tag($0) }
                } label: {
                    Text("Sound")
                    Text("Plays once when you pick it, so you hear it first.")
                }
                .disabled(mail.prefs.tellAbout == "nothing")
                .onChange(of: mail.prefs.sound) { _, new in
                    MailNotices.play(new)
                    MailNotices.installSound(new)
                }
                Toggle("Play the sound when Kea is in front too", isOn: $mail.prefs.soundInFront)
                    .disabled(mail.prefs.sound.isEmpty || mail.prefs.tellAbout == "nothing")
            } header: {
                Text("New mail")
            } footer: {
                Text("The number on the Mail button always counts every unread mail. Focus on the Mac holds Kea’s banners like any other app’s.")
            }

            Section {
                Picker("Time to undo a send", selection: $mail.prefs.undoSeconds) {
                    Text("5 seconds").tag(5)
                    Text("8 seconds").tag(8)
                    Text("15 seconds").tag(15)
                    Text("30 seconds").tag(30)
                }
                Picker(selection: $mail.prefs.waitingDays) {
                    Text("2 days").tag(2)
                    Text("3 days").tag(3)
                    Text("5 days").tag(5)
                    Text("7 days").tag(7)
                } label: {
                    Text("Waiting on Others")
                    Text("Your own mail with no answer shows there after this long.")
                }
            } header: {
                Text("Sending")
            }

            Section {
                LabeledContent("Microsoft app ID") {
                    TextField("", text: $mail.prefs.microsoftClientID, prompt: Text("Needed for Outlook and Hotmail")).textFieldStyle(.roundedBorder).frame(width: 300)
                }
                LabeledContent("Google app ID") {
                    TextField("", text: $mail.prefs.googleClientID, prompt: Text("Only when app passwords are off")).textFieldStyle(.roundedBorder).frame(width: 300)
                }
                LabeledContent("Google app secret") {
                    SecureField("", text: $googleSecret, prompt: Text("Goes with the Google app ID")).textFieldStyle(.roundedBorder).frame(width: 300)
                        .onChange(of: googleSecret) { _, new in MailSignIns.googleSecret = new.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
                LabeledContent("Fastmail app ID") {
                    TextField("", text: $mail.prefs.fastmailClientID, prompt: Text("Only to sign in on Fastmail’s page")).textFieldStyle(.roundedBorder).frame(width: 300)
                }
            } header: {
                Text("Sign-in apps")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Microsoft only lets mail apps in through its own sign-in page, and that page wants to know which app is asking. You make that ID once, for free, at entra.microsoft.com › App registrations: any account type, kind “Mobile and desktop”, redirect http://localhost. Paste the Application (client) ID here.")
                    Text("Gmail, iCloud, Yahoo and Fastmail work with an app password and need nothing here.")
                }
            }
        }
        .formStyle(.grouped)
        // "Edit Account…" in the Mail sidebar opens this pane with that account's details showing.
        .onAppear { showEditing() }
        .onChange(of: mail.editing) { _, _ in showEditing() }
        .onChange(of: mail.prefs) { _, _ in mail.reloadSoon() }
    }

    private var claudeNote: String {
        let on = mail.accounts.filter(\.claude).count
        if !AIHub.shared.hasOutside { return "No provider set up" }
        return on == 0 ? "Off" : (on == mail.accounts.count ? "On" : "On for \(on) of \(mail.accounts.count)")
    }

    private func how(_ account: MailAccount) -> String {
        let name = MailAddChoice.all.first { $0.id == account.provider }?.title ?? "IMAP"
        let health: String
        switch mail.health[account.id] {
        case .signIn?: health = "sign in again"
        case .offline?: health = "offline"
        default: health = account.signIn == .password ? (account.provider == "other" ? "password" : "app password") : "signed in"
        }
        guard account.provider == "other" else { return name + ", " + health }
        return (account.isPOP ? "POP, " : "") + account.imapHost + ", " + health + (account.notPrivate ? ", not private" : "")
    }

    @ViewBuilder
    private func details(_ account: MailAccount) -> some View {
        let bound = Binding<MailAccount>(get: { mail.account(account.id) ?? account }, set: { mail.update($0) })
        LabeledContent("Name in lists") { TextField("", text: bound.name).textFieldStyle(.roundedBorder).frame(width: 300) }
        LabeledContent("Your name on mail") { TextField("", text: bound.displayName).textFieldStyle(.roundedBorder).frame(width: 300) }
        Picker("Desk", selection: Binding(get: { bound.wrappedValue.deskID ?? "" }, set: { bound.wrappedValue.deskID = $0.isEmpty ? nil : $0 })) {
            ForEach(app.desks) { desk in Label(desk.name, systemImage: Symbol.filled(desk.symbol)).tag(desk.id) }
        }
        LabeledContent("Signature") {
            TextEditor(text: bound.signature).font(.system(size: 13)).frame(width: 300, height: 60)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
        }
        Toggle(isOn: Binding(get: { !bound.wrappedValue.quiet }, set: { bound.wrappedValue.quiet = !$0 })) {
            Text("Tell me about new mail of this account")
            Text("Off: no letter in the Dock, no banner and no card for it. The number on the Mail button still counts it.")
        }
        if account.isPOP {
            Picker(selection: bound.popEveryMinutes) {
                Text("Every minute").tag(1)
                Text("Every 5 minutes").tag(5)
                Text("Every 15 minutes").tag(15)
                Text("Every 30 minutes").tag(30)
            } label: {
                Text("Check for new mail")
                Text("A POP server cannot say when mail lands, so Kea asks it.")
            }
        }
        // The switch is there with no provider too: agents you connect from outside go by it as well.
        Toggle(isOn: bound.claude) {
            Text("Let AI outside this Mac read mail from this account")
            Text(AIHub.shared.hasOutside ? "Claude or another provider you added, the Assistant when it runs on one, and agents and plugins you let read mail. Only when you ask, and only the mails it needs. A model on this Mac needs no leave."
                 : "For agents and plugins you let read mail. Kea’s own summaries and answers also need a provider from Settings › AI. A model on this Mac needs no leave.")
        }
        Toggle(isOn: bound.sortOutside) {
            Text("Let it sort this account’s mail too")
            Text("Each new mail of this account then goes to the model picked for sorting in Settings › AI. It says what the mail is and if it needs your answer. Off: only a model on this Mac sorts it.")
        }
        .disabled(!AIHub.shared.hasOutside || !bound.wrappedValue.claude)
        .onChange(of: bound.wrappedValue.sortOutside) { _, _ in mail.sortSoon() }
        if account.provider == "other" {
            LabeledContent {
                Button("Servers and Password…") { fix(account) }.controlSize(.small)
            } label: {
                Text(account.isJMAP ? "JMAP server" : (account.isPOP ? "POP and sending servers" : "IMAP and sending servers"))
                if account.notPrivate {
                    Text("Not private: a server of this account has no encryption, so your password and mail travel in the open.")
                }
            }
        } else {
            LabeledContent("Sign-in") {
                Button(account.signIn == .password ? "Change the Password…" : "Sign In Again…") { fix(account) }.controlSize(.small)
            }
        }
    }

    private var tellNote: String {
        switch mail.prefs.tellAbout {
        case "all": return "Every new mail in an inbox, newsletters and receipts too."
        case "nothing": return "No letter in the Dock, no banner, no card and no sound."
        default: return "People you have written to and sign-in codes get a banner. Other people wait in Notification Center. Newsletters and receipts only move the number."
        }
    }

    private func add() {
        mail.adding = MailAddModel()
        showMail()
    }

    private func fix(_ account: MailAccount) {
        mail.adding = MailAddModel(fixing: account)
        showMail()
    }

    /// The card for adding an account lives in the browser window's Mail place.
    private func showMail() {
        app.browser.showMail()
        app.browser.window?.makeKeyAndOrderFront(nil)
    }

    private func showEditing() {
        guard let id = mail.editing else { return }
        mail.editing = nil
        picked = id
    }

    private func remove() {
        guard let id = picked, let account = mail.account(id) else { return }
        mail.askToRemove(account)
        if mail.account(id) == nil { picked = nil }
    }
}
