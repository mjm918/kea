import KeaCore
import SwiftUI

/// The sidebar while you are in Mail: the lists you can pick, in place of a desk's tabs.
struct MailSidebarPage: View {
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    private let mail = MailModel.shared
    /// The group whose name is being typed over, in its row.
    @State private var renaming: String?
    @State private var newName = ""
    @FocusState private var typingName: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "envelope.fill").font(.system(size: 13, weight: .medium)).foregroundStyle(theme.ink.opacity(0.8))
                Text("Mail").font(theme.font(1, weight: .semibold, title: true)).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 19)
            .frame(height: 30)
            .padding(.bottom, 6)

            Button { mail.newMessage() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).frame(width: 16)
                    Text("New Message").font(theme.font())
                    Spacer()
                    Text("⌘N").font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.5))
                }
                .foregroundStyle(theme.ink)
            }
            .buttonStyle(RowButtonStyle())
            .padding(.horizontal, 10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    SidebarHeader(text: "Inboxes", first: true)
                    if mail.accounts.count > 1 {
                        row(.inbox(nil)).contextMenu { MailInboxMenu(account: nil) }
                        ForEach(mail.accounts) { account in
                            row(.inbox(account.id)).contextMenu { MailInboxMenu(account: account.id) }
                        }
                    } else {
                        row(.inbox(nil), title: "Inbox", symbol: "tray.fill").contextMenu { MailInboxMenu(account: nil) }
                    }
                    Button { mail.adding = MailAddModel() } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).frame(width: 16)
                            Text("Add Account").font(theme.font())
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(theme.ink.opacity(0.6))
                    }
                    .buttonStyle(RowButtonStyle())
                    .help("Add another mail address. Gmail, Outlook, iCloud, or any IMAP, POP or JMAP server.")
                    SidebarHeader(text: "Smart")
                    row(.needsReply)
                    row(.waiting)
                    row(.snoozed)
                    row(.sendLater)
                    row(.followUps)
                    SidebarHeader(text: "Sorted for you")
                    ForEach(MailModel.builtInKinds.filter { !mail.prefs.kindsHidden.contains($0) }, id: \.self) { kind in
                        row(.kind(kind)).contextMenu { MailGroupMenu(place: .kind(kind)) }
                    }
                    ForEach(mail.prefs.groups) { group in
                        if renaming == group.id {
                            nameField(group)
                        } else {
                            row(.group(group.id)).contextMenu {
                                MailGroupMenu(place: .group(group.id)) {
                                    newName = group.name
                                    renaming = group.id
                                    typingName = true
                                }
                            }
                        }
                    }
                    Button { mail.grouping = MailGroupDraft() } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).frame(width: 16)
                            Text("New Group").font(theme.font())
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(theme.ink.opacity(0.6))
                    }
                    .buttonStyle(RowButtonStyle())
                    .help("Say which mail goes in it, like “all the mail from YouTrack”. Kea keeps it filled.")
                    .contextMenu {
                        if !mail.prefs.kindsHidden.isEmpty { Button("Show Hidden Groups") { mail.prefs.kindsHidden = [] } }
                    }
                    SidebarHeader(text: "More")
                    row(.role("drafts"))
                    ForEach(["sent", "archive", "junk", "trash"], id: \.self) { role in
                        row(.role(role)).contextMenu { MailFolderMenu(role: role) }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 1)
                .padding(.bottom, 8)
            }
            .scrollIndicators(.never)

            trouble
            freshness
        }
    }

    /// How fresh the mail is, at the foot: "Live" while a server tells Kea the moment mail lands, or when
    /// a server that cannot do that was last asked. A click asks every server now.
    @ViewBuilder private var freshness: some View {
        if !mail.accounts.isEmpty {
            TimelineView(.periodic(from: .now, by: 20)) { context in
                let line = freshWords(now: context.date)
                Button { mail.refresh() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: line.live ? "dot.radiowaves.left.and.right" : "clock.fill").font(.system(size: 10, weight: .medium))
                        Text(line.words).font(theme.font(-1)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(theme.ink.opacity(0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(line.help)
                .padding(.horizontal, 19)
                .padding(.top, 6)
                .padding(.bottom, 8)
            }
        }
    }

    private func freshWords(now: Date) -> (words: String, live: Bool, help: String) {
        let good = mail.accounts.filter { account in
            switch mail.health[account.id] { case .offline?, .signIn?: false; default: true }
        }
        guard !good.isEmpty else { return ("Not connected", false, "Click to try again.") }
        if good.contains(where: { mail.health[$0.id] == .working }) { return ("Getting mail…", true, "Kea is asking the server.") }
        let asked = good.filter(\.isPOP)
        let live = good.count - asked.count
        func ago(_ account: MailAccount) -> String {
            guard let when = mail.checked[account.id] else { return "not checked yet" }
            let minutes = Int(now.timeIntervalSince(when) / 60)
            return minutes < 1 ? "checked just now" : "checked \(minutes) min ago"
        }
        if asked.isEmpty {
            return ("Live", true, "The server tells Kea the moment a mail lands. Click to ask now anyway (⌥⌘N).")
        }
        // The one that was asked longest ago is the one to know about.
        let oldest = asked.min { (mail.checked[$0.id] ?? .distantPast) < (mail.checked[$1.id] ?? .distantPast) } ?? asked[0]
        let every = oldest.popEveryMinutes == 1 ? "every minute" : "every \(oldest.popEveryMinutes) minutes"
        let help = "A POP server cannot say when mail lands, so Kea asks it \(every). Click to ask now (⌥⌘N)."
        let words = ago(oldest).prefix(1).uppercased() + ago(oldest).dropFirst()
        return (live > 0 ? "Live · \(oldest.name) \(ago(oldest))" : words, live > 0, help)
    }

    /// A group's row while its name is typed over. Return keeps the name, Escape leaves it.
    private func nameField(_ group: MailGroup) -> some View {
        HStack(spacing: 8) {
            Image(systemName: group.symbol).font(.system(size: 12, weight: .medium)).frame(width: 16).foregroundStyle(theme.ink.opacity(0.8))
            TextField("", text: $newName).textFieldStyle(.plain).font(theme.font()).foregroundStyle(theme.ink)
                .focused($typingName)
                .onSubmit { endRenaming(keep: true) }
                .onExitCommand { endRenaming(keep: false) }
                .onChange(of: typingName) { _, typing in if !typing { endRenaming(keep: true) } }
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        .background(theme.selected, in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
    }

    private func endRenaming(keep: Bool) {
        guard let id = renaming else { return }
        renaming = nil
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard keep, !name.isEmpty, var group = mail.group(id), group.name != name else { return }
        group.name = name
        mail.saveGroup(group)
    }

    private func row(_ place: MailPlace, title: String? = nil, symbol: String? = nil) -> some View {
        let count = mail.counts[place] ?? 0
        // An account with a server that has no encryption wears an open lock, so it is never forgotten.
        var unlocked = false
        if case .inbox(let id) = place {
            unlocked = id.map { mail.account($0)?.notPrivate == true } ?? (mail.accounts.count == 1 && mail.accounts[0].notPrivate)
        }
        return Button {
            if !mail.searchText.isEmpty { mail.searchText = "" }
            mail.place = place
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol ?? place.symbol).font(.system(size: 12, weight: .medium)).frame(width: 16).foregroundStyle(theme.ink.opacity(0.8))
                Text(title ?? place.title).font(theme.font()).lineLimit(1)
                if unlocked {
                    Image(systemName: "lock.open.fill").font(.system(size: 9, weight: .medium)).foregroundStyle(theme.ink.opacity(0.5))
                        .help("Not private: this account’s server has no encryption, so your password and mail travel in the open.")
                        .accessibilityLabel("Not private")
                }
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)").font(theme.font(-1)).monospacedDigit().foregroundStyle(theme.ink.opacity(0.55))
                }
            }
            .foregroundStyle(theme.ink)
        }
        .buttonStyle(RowButtonStyle(selected: mail.place == place))
        .accessibilityLabel(count > 0 ? "\(title ?? place.title), \(count)" : (title ?? place.title))
    }

    /// An account that cannot reach its server or must sign in again, said quietly at the foot of the list.
    @ViewBuilder private var trouble: some View {
        let bad = mail.accounts.compactMap { account -> (MailAccount, String, Bool)? in
            switch mail.health[account.id] {
            case .offline(let why): (account, why, false)
            case .signIn(let why): (account, why, true)
            default: nil
            }
        }
        if !bad.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(bad, id: \.0.id) { account, why, signIn in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: signIn ? "key.fill" : "wifi.slash").font(.system(size: 10, weight: .medium)).foregroundStyle(theme.ink.opacity(0.6))
                        Text(signIn ? "\(account.name) needs you to sign in again" : "\(account.name) is offline")
                            .font(theme.font(-1)).foregroundStyle(theme.ink.opacity(0.75)).lineLimit(2)
                        Spacer(minLength: 4)
                        // A certificate that changed is looked at in the account's own card, where it can be trusted.
                        let fix = signIn || (why.contains("certificate") && account.provider == "other")
                        Button(fix ? "Fix" : "Retry") {
                            if fix { mail.adding = MailAddModel(fixing: account) } else { mail.refresh() }
                        }
                        .buttonStyle(.plain)
                        .font(theme.font(-1, weight: .medium))
                        .foregroundStyle(theme.accent)
                    }
                    .help(why)
                }
            }
            .padding(.horizontal, 19)
            .padding(.vertical, 8)
        }
    }
}
