import AppKit
import KeaCore
import SwiftUI

/// Passwords from your other Macs that are here but cannot be put away: this Mac has no vault yet, or it is locked.
/// Kea says so once, where it is seen. After that the line in Settings › Sync is enough.
@MainActor
enum PasswordsWaiting {
    private static var sync: SyncModel { .shared }

    static var count: Int {
        guard sync.on, sync.config.passwords, Vault.shared.state != .unlocked else { return 0 }
        return sync.report.waiting["password"] ?? 0
    }

    static var asking: Bool { count > 0 && sync.config.passwordsAsked != true }

    static func words(_ count: Int) -> String { count == 1 ? "1 password" : "\(count) passwords" }

    /// What the button does: a vault is made first when there is none.
    static var verb: String { Vault.shared.state == .none ? "Set Up…" : "Unlock…" }

    static func notNow() { sync.config.passwordsAsked = true }

    /// Opens the vault, or makes it, and has sync bring them in at once.
    static func get() {
        Task {
            let waiting = count
            let reason = Vault.shared.state == .none
                ? "This Mac needs a master password of its own for \(words(waiting)) from your other Mac. It can be the same one."
                : "To bring in \(words(waiting)) from your other Mac."
            guard waiting > 0, await VaultPrompt.ready(reason: reason) else { return }
            sync.config.passwordsAsked = true
            sync.bringPasswords(waiting)
        }
    }
}

/// At the bottom of the window, once.
struct PasswordsWaitingBar: View {
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill").font(.system(size: 17)).foregroundStyle(theme.ink).frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(PasswordsWaiting.words(PasswordsWaiting.count)) from your other Mac").font(theme.font()).foregroundStyle(theme.ink)
                Text(Vault.shared.state == .none ? "Choose a master password to get them." : "Unlock your passwords to get them.")
                    .font(theme.font(-2)).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Not Now") { PasswordsWaiting.notNow() }.buttonStyle(BarButtonStyle())
            Button(PasswordsWaiting.verb) { PasswordsWaiting.get() }.buttonStyle(BarButtonStyle(main: true))
        }
        .padding(.leading, 12).padding(.trailing, 10).padding(.vertical, 9)
        .frame(maxWidth: 540)
        .panelSurface(radius: 14)
    }
}
