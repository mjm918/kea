import AppKit
import AuthenticationServices
import KeaCore

/// Brings in what another password manager hands over through the Mac's "export to another app": Apple
/// Passwords, 1Password, Bitwarden. Passwords, passkeys, two-factor codes, cards, addresses and notes go into
/// the vault. Passkeys are the reason this exists: a passwords file (.csv) can't carry them, and without
/// Apple's browser permission Kea can't ask Apple Passwords for one while you sign in.
@MainActor
enum PasswordsImport {
    /// Whether another password manager can pick Kea. The Mac lists an app in "export to another app" only when
    /// the app holds a password extension, and Kea's is put in only by builds signed with Apple's AutoFill
    /// permission (see scripts/build-app.sh).
    static var offered: Bool {
        guard let folder = Bundle.main.builtInPlugInsURL else { return false }
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent("KeaPasswords.appex").path)
    }

    /// What the last hand-over did, in words. Tests read it.
    static var last = ""

    static func handles(_ activity: NSUserActivity) -> Bool {
        activity.activityType == ASCredentialExchangeActivity
    }

    /// The Mac opened Kea because the user picked it in another app's export list.
    static func begin(_ activity: NSUserActivity) {
        let value = activity.userInfo?[ASCredentialImportToken]
        guard let token = value as? UUID ?? (value as? String).flatMap(UUID.init(uuidString:)) else {
            tell("Kea couldn’t take the passwords", "The other app sent nothing to pick them up with. Start the export again.")
            return
        }
        Task {
            do {
                let data = try await ASCredentialImportManager().importCredentials(token: token)
                await take(data)
            } catch ASAuthorizationError.canceled {
                // The user closed the Mac's own box: nothing to say.
            } catch {
                let code = (error as NSError).code
                tell("Kea couldn’t take the passwords", "The Mac stopped the hand-over before Kea got anything (code \(code)). Start the export again in the other app.")
            }
        }
    }

    /// Keeps what was handed over. The vault has to be open, so this asks for it first.
    static func take(_ data: ASExportedCredentialData) async {
        let entries = entries(in: data)
        let from = data.exporterDisplayName.isEmpty ? "the other app" : data.exporterDisplayName
        guard !entries.isEmpty else { tell("Nothing to bring in", "\(from) sent no passwords or passkeys."); return }
        let count = entries.count == 1 ? "1 item" : "\(entries.count) items"
        guard await VaultPrompt.ready(reason: "Kea keeps the \(count) from \(from) in its vault."),
              let result = Vault.shared.add(exchanged: entries) else {
            tell("Nothing was saved", "Kea’s vault has to be open to keep the \(count) from \(from). Start the export again when you’re ready.")
            return
        }
        let headline = result.kept == 0 && result.codes == 0 ? "Nothing new from \(from)" : "Kea now has \(result.keptText) from \(from)"
        var lines = [result.detail]
        if result.passkeys > 0 { lines.append("Sites that ask for a passkey now get it from Kea, with Touch ID.") }
        tell(headline, lines.filter { !$0.isEmpty }.joined(separator: "\n\n"), showVault: result.kept > 0)
    }

    /// The steps, for the Import menu: the hand-over starts in the other app, not in Kea.
    static func explain() {
        let alert = NSAlert()
        alert.messageText = "Bring in passwords and passkeys from Apple Passwords"
        alert.informativeText = """
            1. Open the Passwords app and unlock it.
            2. Open its File menu and choose the export to an app (not the one to a file).
            3. Pick Kea in the list.

            Kea opens and keeps them in its vault. Nothing is removed from Passwords. \
            Other password managers that can export to another app work the same way.
            """
        alert.icon = NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil)
        alert.addButton(withTitle: "Open Passwords")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Passwords.app"))
    }

    private static func tell(_ headline: String, _ detail: String, showVault: Bool = false) {
        last = detail.isEmpty ? headline : headline + " | " + detail.replacingOccurrences(of: "\n", with: " ")
        // A test copy never puts a box on the screen of the person using this Mac.
        guard !Passkeys.testing else { return }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = headline
        alert.informativeText = detail
        alert.icon = NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil)
        alert.addButton(withTitle: showVault ? "Show Passwords" : "OK")
        if showVault { alert.addButton(withTitle: "Done") }
        if alert.runModal() == .alertFirstButtonReturn, showVault { (NSApp.delegate as? AppDelegate)?.showSettings(pane: "passwords") }
    }

    // MARK: Apple's shapes into Kea's

    static func entries(in data: ASExportedCredentialData) -> [ExchangedEntry] {
        data.accounts.flatMap(\.items).map { item in
            ExchangedEntry(title: item.title, urls: item.scope?.urls.map(\.absoluteString) ?? [], created: item.created,
                           modified: item.lastModified, favourite: item.favorite, parts: item.credentials.flatMap(parts(of:)))
        }.filter { !$0.parts.isEmpty }
    }

    private static func parts(of credential: ASImportableCredential) -> [ExchangedEntry.Part] {
        switch credential {
        case .basicAuthentication(let login):
            return [.password(username: login.userName?.value ?? "", password: login.password?.value ?? "")]
        case .passkey(let key):
            return [.passkey(site: key.relyingPartyIdentifier, username: key.userName, displayName: key.userDisplayName,
                             credentialID: key.credentialID, userHandle: key.userHandle, key: key.key)]
        case .totp(let code):
            return [.code(secret: code.secret, digits: Int(code.digits), period: Int(code.period), algorithm: code.algorithm.rawValue)]
        case .note(let note):
            return [.note(note.content.value)]
        case .creditCard(let card):
            return [.card(holder: card.fullName?.value ?? "", number: card.number?.value ?? "", expiry: card.expiryDate?.value ?? "",
                          code: card.verificationNumber?.value ?? "")]
        case .address(let address):
            return [.address(street: address.streetAddress?.value ?? "", city: address.city?.value ?? "", region: address.territory?.value ?? "",
                             postcode: address.postalCode?.value ?? "", country: address.country?.value ?? "", phone: address.telephone?.value ?? "")]
        case .customFields(let custom):
            // Extra boxes the other app let the user add: kept as lines of a note, so nothing is dropped.
            let lines = custom.fields.filter { !$0.value.isEmpty }.map { field in (field.label.map { $0 + ": " } ?? "") + field.value }
            return lines.isEmpty ? [] : [.note(lines.joined(separator: "\n"))]
        case .itemReference, .personName:
            return []
        case .generatedPassword: return [.other("suggested passwords")]
        case .wifi: return [.other("Wi-Fi passwords")]
        case .sshKey: return [.other("SSH keys")]
        case .apiKey: return [.other("API keys")]
        case .driversLicense, .identityDocument, .passport: return [.other("identity papers")]
        @unknown default: return [.other("items of a kind Kea doesn’t know")]
        }
    }
}
