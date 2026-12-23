import AppKit
import KeaCore
import SwiftUI

/// The vault in the toolbar: a shield that opens a popover to unlock, search, show, copy, fill and delete.
final class PasswordsPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        ctx.add(.toolbarItem, "button", order: 895, .toolbarItem(.init(symbol: "lock.shield.fill", help: "Passwords", placement: "trailing", native: "vault")))
        ctx.add(.command, "lock", order: 41, .command(.init(title: "Lock Passwords", subtitle: "Lock the vault now", symbol: "lock.fill") {
            AppModel.shared.browser.commandBarOpen = false
            Vault.shared.lock()
            AppModel.shared.toast("Passwords locked")
        }))
        ctx.onUnload { Vault.shared.lock() }
    }
}

struct VaultButton: View {
    @Environment(\.chrome) private var chrome
    @State private var showing = false
    private let vault = Vault.shared

    var body: some View {
        let open = vault.state == .unlocked
        Button { showing.toggle() } label: {
            Image(systemName: open ? "checkmark.shield.fill" : "lock.shield.fill")
                .font(.system(size: 13, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(chrome.ink.opacity(0.86))
        .help(open ? "Passwords (unlocked)" : "Passwords")
        .accessibilityLabel("Passwords")
        .onAppear { vault.start() }
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VaultPopover { showing = false }
        }
    }
}

#if DEBUG
extension VaultButton {
    /// The panel, for a test that draws it into a file (a popover is not one of the app's windows).
    static var testPanel: some View { VaultPopover(close: {}) }
}
#endif

private struct VaultPopover: View {
    let close: () -> Void
    @Environment(\.browser) private var browser
    private let vault = Vault.shared

    var body: some View {
        Group {
            switch vault.state {
            case .none: setup
            case .locked: VaultPopoverUnlock()
            case .unlocked: VaultPopoverList(close: close)
            }
        }
        .frame(width: 380)
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Kea Passwords", systemImage: "lock.shield.fill").font(.system(size: 13, weight: .semibold))
            Text("Keep your passwords, passkeys, cards, addresses and notes in a vault only your master password opens.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Set Up…") {
                    close()
                    (NSApp.delegate as? AppDelegate)?.showSettings(pane: "passwords")
                }
                .buttonStyle(BarButtonStyle(main: true))
            }
        }
        .padding(14)
    }
}

private struct VaultPopoverUnlock: View {
    private let vault = Vault.shared
    @State private var password = ""
    @State private var wrong = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Passwords Are Locked", systemImage: "lock.fill").font(.system(size: 13, weight: .semibold))
            HStack(spacing: 8) {
                SecureField("Master password", text: $password)
                    .textFieldStyle(.roundedBorder).focused($focused).onSubmit(unlock)
                Button("Unlock", action: unlock).buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction).disabled(password.isEmpty)
            }
            if wrong { Text("That master password is not right.").font(.system(size: 12)).foregroundStyle(.red) }
            if vault.touchIDReady {
                Button { Task { _ = await vault.unlockWithTouchID() } } label: { Label("Unlock with Touch ID", systemImage: "touchid") }
                    .buttonStyle(BarButtonStyle(small: true))
            }
        }
        .padding(14)
        .onAppear { focused = true }
    }

    private func unlock() {
        wrong = !vault.unlock(password: password)
        if !wrong { password = "" }
    }
}

private struct VaultPopoverList: View {
    let close: () -> Void
    @Environment(\.browser) private var browser
    private let vault = Vault.shared
    @State private var search = ""
    @FocusState private var focused: Bool

    var body: some View {
        let host = browser.tab?.url?.host?.lowercased() ?? ""
        let here = host.isEmpty ? [] : vault.passkeys(forHost: host).filter { Vault.usable($0, in: browser.desk) } + vault.logins(for: host, in: browser.desk, anyDesk: false)
        let found = matches()
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                TextField("Search passwords", text: $search).textFieldStyle(.plain).focused($focused)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Clear")
                }
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(12)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    let rest = search.isEmpty ? found.filter { item in !here.contains { $0.id == item.id } } : found
                    if search.isEmpty, !here.isEmpty {
                        heading("On This Site")
                        ForEach(here) { item in VaultPopoverRow(item: item, canFill: true, close: close) }
                        if !rest.isEmpty { heading("All Items") }
                    }
                    ForEach(rest) { item in
                        VaultPopoverRow(item: item, canFill: here.contains { $0.id == item.id }, close: close)
                    }
                    if found.isEmpty {
                        Text(vault.items.isEmpty ? "Nothing saved yet. Kea offers to save a password when you sign in."
                                                 : "Nothing matches “\(search)”.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 24).multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
            .frame(maxHeight: 380)
            .fixedSize(horizontal: false, vertical: true)

            Divider()
            HStack(spacing: 4) {
                Button { vault.lock() } label: { Label("Lock", systemImage: "lock.fill") }
                    .help("Lock the vault now")
                Spacer()
                Button {
                    close()
                    (NSApp.delegate as? AppDelegate)?.showSettings(pane: "passwords")
                } label: { Label("All Passwords", systemImage: "arrow.up.forward.app") }
                    .help("Open Passwords in Settings, to add or edit items")
            }
            .buttonStyle(BarButtonStyle(small: true))
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .onAppear { focused = true; vault.used() }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2)
    }

    private func matches() -> [VaultItem] {
        let all = vault.items.sorted { ($0.favourite ? 0 : 1, $0.name.lowercased()) < ($1.favourite ? 0 : 1, $1.name.lowercased()) }
        let words = search.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return all }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(words) || $0.username.localizedCaseInsensitiveContains(words)
                || $0.sites.contains { $0.localizedCaseInsensitiveContains(words) } || $0.cardholder.localizedCaseInsensitiveContains(words)
                || $0.street.localizedCaseInsensitiveContains(words) || $0.fullName.localizedCaseInsensitiveContains(words)
        }
    }
}

/// One item: its name and user name, the secret hidden until asked, and buttons to fill, show, copy and delete.
private struct VaultPopoverRow: View {
    let item: VaultItem
    let canFill: Bool
    let close: () -> Void
    @Environment(\.browser) private var browser
    private let vault = Vault.shared
    @State private var hovering = false
    @State private var reveal = false
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 10) {
            VaultIcon(item: item, size: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name.isEmpty ? "No name" : item.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                HStack(spacing: 5) {
                    if !detail.isEmpty { Text(detail).lineLimit(1) }
                    if !secret.isEmpty {
                        if !detail.isEmpty { Text("·") }
                        Text(reveal ? secret : String(repeating: "•", count: min(max(secret.count, 6), 12)))
                            .font(.system(size: 11, design: .monospaced)).lineLimit(1).textSelection(.enabled)
                    }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if confirming {
                Button("Cancel") { withAnimation(.snappy) { confirming = false } }
                    .buttonStyle(BarButtonStyle(small: true)).fixedSize()
                Button("Delete", role: .destructive) { withAnimation(.snappy) { vault.delete(item) } }
                    .buttonStyle(BarButtonStyle(danger: true, small: true)).fixedSize()
            } else {
                HStack(spacing: 0) {
                    if canFill, item.kind == .login {
                        icon("key.fill", "Fill in on this page") { fill() }
                    }
                    if !secret.isEmpty {
                        icon(reveal ? "eye.slash.fill" : "eye.fill", reveal ? "Hide" : "Show") { reveal.toggle(); vault.used() }
                        icon("doc.on.doc.fill", "Copy \(secretName)") { vault.copy(secret, "the \(secretName)") }
                    }
                    icon("trash.fill", "Delete") { withAnimation(.snappy) { confirming = true } }
                }
                .opacity(hovering ? 1 : 0.55)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(.primary.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            if !item.username.isEmpty { Button("Copy User Name") { vault.copy(item.username, "the user name") } }
            if !secret.isEmpty { Button("Copy \(secretName.capitalized)") { vault.copy(secret, "the \(secretName)") } }
            if let setup = TOTP.setup(item.totp) { Button("Copy 2FA Code") { vault.copy(TOTP.code(setup), "the 2FA code") } }
            Divider()
            Button("Delete…", role: .destructive) { confirming = true }
        }
    }

    private var detail: String {
        switch item.kind {
        case .login: item.username.isEmpty ? (item.sites.first ?? "") : item.username
        case .card: item.cardholder
        case .note: "Secure note"
        case .address: item.addressSummary
        case .passkey: item.username.isEmpty ? "Passkey" : "Passkey · \(item.username)"
        }
    }

    private var secret: String {
        switch item.kind {
        case .login: item.password
        case .card: item.number
        case .note: item.notes
        case .address, .passkey: ""
        }
    }

    private var secretName: String {
        switch item.kind { case .login: "password"; case .card: "card number"; case .note: "note"; case .address, .passkey: "" }
    }

    private func icon(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(IconButtonStyle(tint: .primary, size: 24, iconSize: 11))
            .help(help)
            .accessibilityLabel(help)
    }

    private func fill() {
        guard let tab = browser.tab, let host = tab.webView.url?.host?.lowercased() else { return }
        close()
        Task {
            await Autofill.fill(tab, mode: "login", ["username": item.username, "password": item.password], site: host)
            if let setup = TOTP.setup(item.totp) { vault.copy(TOTP.code(setup), "the 2FA code") }
        }
    }
}
