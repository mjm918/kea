import AppKit
import WebKit
import ObjectiveC

/// WebKit switches that have no published name. Each is asked for first, so a WebKit without one changes nothing.
@MainActor
enum Hidden {
    /// Sets an on/off switch, such as `_setScreenCaptureEnabled:`. False when this WebKit does not have it.
    @discardableResult
    static func set(_ object: NSObject, _ setter: String, _ on: Bool) -> Bool {
        let call = NSSelectorFromString(setter)
        guard object.responds(to: call), let method = class_getInstanceMethod(type(of: object), call) else { return false }
        typealias Call = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method_getImplementation(method), to: Call.self)(object, call, on)
        return true
    }

    /// Reads a yes/no value, such as `_isRedirect`. False when this WebKit does not have it.
    static func isOn(_ object: NSObject, _ name: String) -> Bool {
        object.responds(to: NSSelectorFromString(name)) && object.value(forKey: name) as? Bool == true
    }

    /// Reads an object, such as `_mainFrameNavigation`. Nil when this WebKit does not have it.
    static func object(_ object: NSObject, _ name: String) -> AnyObject? {
        object.responds(to: NSSelectorFromString(name)) ? object.value(forKey: name) as AnyObject? : nil
    }

    /// Reads an address, such as `_originalURL`. Nil when this WebKit does not have it.
    static func url(_ object: NSObject, _ name: String) -> URL? {
        object.responds(to: NSSelectorFromString(name)) ? object.value(forKey: name) as? URL : nil
    }
}

// MARK: - A page that stopped

extension WebTab {
    /// The page's own process stopped: it crashed, or macOS took its memory back. WebKit leaves the tab blank.
    /// Kea opens the page again, as Safari does. If it stops again right away, Kea says so and waits for you.
    func pageStopped() {
        hangs = false
        guard !endingHungPage else { return }
        isLoading = false
        hasVideo = false
        // WebKit forgets the address of a page that stopped. Its way back still has it.
        guard let was = url ?? webView.backForwardList.currentItem?.url, !isStartPage else { return }
        let again = Date().timeIntervalSince(lastStop) < 30
        lastStop = Date()
        // A tab that is not on screen opens again when you come back to it.
        guard webView.window != nil, !webView.isHiddenOrHasHiddenAncestor else {
            reloadWhenShown = true
            url = was
            return
        }
        if again {
            stopped = true
            url = was
            browser?.tabChanged(self)
        } else {
            webView.reload()
            AppModel.shared.toast("This page stopped working, so Kea opened it again.")
        }
    }
}

// MARK: - The browser's own sign-in box

/// Some sites ask the browser itself for a name and password before any page shows: routers, printers,
/// staging sites. Without an answer the page just fails.
@MainActor
enum SiteSignIn {
    struct Given {
        let host: String
        let name: String
        let password: String
    }

    static func answer(_ challenge: URLAuthenticationChallenge, for tab: WebTab) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        let kinds = [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM, NSURLAuthenticationMethodDefault]
        guard kinds.contains(space.authenticationMethod) else { return (.performDefaultHandling, nil) }
        let host = space.host.lowercased()
        // Only the site in the address bar may ask, or the proxy on the way to it. A picture or a frame from
        // somewhere else cannot put a password box over the page you are on.
        guard space.isProxy() || host == tab.webView.url?.host?.lowercased() else { return (.performDefaultHandling, nil) }
        // What worked earlier this run is used again without asking.
        if challenge.previousFailureCount == 0, let known = challenge.proposedCredential, known.hasPassword { return (.useCredential, known) }
        guard challenge.previousFailureCount < 3, let window = tab.webView.window else { return (.cancelAuthenticationChallenge, nil) }
        tab.signInGiven = nil
        // An agent never answers this: the box is the user's.
        tab.browser?.pageDialogOpened("The site asks for a name and password.")

        let alert = NSAlert()
        let shown = space.port == 80 || space.port == 443 || space.port == 0 ? host : "\(host):\(space.port)"
        alert.messageText = space.isProxy() ? "Sign in to the proxy \(shown)" : "Sign in to \(shown)"
        var lines: [String] = []
        if challenge.previousFailureCount > 0 { lines.append("That name or password was not right.") }
        if let realm = space.realm?.trimmingCharacters(in: .whitespacesAndNewlines), !realm.isEmpty { lines.append("The site says: “\(realm.prefix(120))”") }
        if !space.receivesCredentialSecurely { lines.append("This connection is not secure. Others on the network can read the password you send.") }
        alert.informativeText = lines.joined(separator: "\n\n")

        let name = NSTextField(string: "")
        name.placeholderString = "Name"
        let password = NSSecureTextField(string: "")
        password.placeholderString = "Password"
        // A login the vault has for this site is filled in. It goes nowhere until you press Sign In.
        if challenge.previousFailureCount == 0, Vault.shared.state == .unlocked,
           let saved = Vault.shared.logins(for: host, in: tab.desk, anyDesk: false).first(where: { !$0.password.isEmpty }) {
            name.stringValue = saved.username
            password.stringValue = saved.password
        }
        let fields = NSStackView(views: [name, password])
        fields.orientation = .vertical
        fields.spacing = 8
        fields.frame = NSRect(x: 0, y: 0, width: 260, height: 56)
        for field in [name, password] { field.widthAnchor.constraint(equalToConstant: 260).isActive = true }
        alert.accessoryView = fields
        alert.addButton(withTitle: "Sign In")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = name
        name.nextKeyView = password

        #if DEBUG
        DebugState.signInFields = (name, password)
        defer { DebugState.signInFields = nil }
        #endif
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return (.cancelAuthenticationChallenge, nil) }
        let given = Given(host: host, name: name.stringValue, password: password.stringValue)
        // Kept for this run of Kea only. The vault offers to save it once the page has opened.
        tab.signInGiven = space.isProxy() ? nil : given
        return (.useCredential, URLCredential(user: given.name, password: given.password, persistence: .forSession))
    }

    /// The page opened after a sign-in: the vault offers to keep the name and password, as it does for a form.
    static func opened(_ tab: WebTab) {
        guard let given = tab.signInGiven else { return }
        tab.signInGiven = nil
        guard given.host == tab.webView.url?.host?.lowercased() else { return }
        Autofill.captured(in: tab, username: given.name, password: given.password)
    }
}

// MARK: - Print, and Export as PDF

extension WebTab {
    private func printJob(_ info: NSPrintInfo) -> NSPrintOperation {
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        let job = webView.printOperation(with: info)
        job.jobTitle = title
        // WebKit prints nothing unless its print view has a size.
        job.view?.frame = NSRect(origin: .zero, size: info.paperSize)
        return job
    }

    /// File › Print… (⌘P): the Mac's print sheet for this page. Its PDF menu also saves and shares.
    func printPage() {
        // The PDF editor prints the file itself, with your marks on it.
        if let pdf { return pdf.printOut() }
        guard let window = webView.window, url != nil, !isStartPage, loadError == nil else { return }
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        let job = printJob(info)
        job.showsPrintPanel = true
        job.showsProgressPanel = true
        job.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// File › Export as PDF…: the page as it prints, in pages, written to a file you choose.
    func exportPDF() {
        if let pdf { return pdf.saveAs() }
        guard let window = webView.window, url != nil, !isStartPage, loadError == nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = Self.fileName(title) + ".pdf"
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let file = panel.url else { return }
            MainActor.assumeIsolated { self?.writePDF(to: file) }
        }
    }

    func writePDF(to file: URL) {
        guard let window = webView.window else { return }
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = file
        let job = printJob(info)
        job.showsPrintPanel = false
        job.showsProgressPanel = false
        job.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// A page title as a file name: no slashes or colons, not too long.
    static func fileName(_ title: String) -> String {
        let clean = title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r")).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "Page" : String(clean.prefix(80))
    }
}
