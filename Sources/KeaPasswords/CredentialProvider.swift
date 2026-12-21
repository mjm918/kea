import AppKit
import AuthenticationServices

/// Kea's password extension. The Mac lists an app in another password manager's "export to another app" only
/// when the app holds one of these, so this is what lets Apple Passwords hand its passwords and passkeys to Kea
/// (Kea then takes them in PasswordsImport). It fills nothing in by itself: Kea's passwords live in Kea's own
/// vault, which only Kea opens, so a request from another app is turned down with a line that says where they are.
@objc(KeaCredentialProvider)
final class KeaCredentialProvider: ASCredentialProviderViewController {
    override func loadView() {
        let title = NSTextField(labelWithString: "Your passwords are inside Kea")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let body = NSTextField(wrappingLabelWithString: "Kea fills in passwords and passkeys on the pages you open in Kea. It doesn’t fill them in other apps yet.")
        body.textColor = .secondaryLabelColor
        let done = NSButton(title: "OK", target: self, action: #selector(close))
        done.keyEquivalent = "\r"
        let stack = NSStackView(views: [title, body, done])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.setCustomSpacing(16, after: body)
        stack.widthAnchor.constraint(equalToConstant: 380).isActive = true
        view = stack
    }

    @objc private func close() { stop(.userCanceled) }

    private func stop(_ code: ASExtensionError.Code) {
        extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: code.rawValue))
    }

    // Asked to fill in without showing anything: Kea has nothing to give another app.
    override func provideCredentialWithoutUserInteraction(for credentialRequest: any ASCredentialRequest) {
        stop(.credentialIdentityNotFound)
    }

    override func provideCredentialWithoutUserInteraction(for credentialIdentity: ASPasswordCredentialIdentity) {
        stop(.credentialIdentityNotFound)
    }

    // Asked for a list to pick from, or opened from System Settings: the view above says where the passwords are.
    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {}
    override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest) {}
    override func prepareInterfaceForExtensionConfiguration() {}
}
