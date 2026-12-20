import AppKit

/// Links on a page that open another app (zoom:, slack:, mailto: …). Mail, phone and FaceTime links open
/// straight away; others ask first, naming the app; links that reach files or shares on other machines
/// (smb:, afp:, file: …) never open from a page.
@MainActor enum ExternalLinks {
    static let blocked: Set<String> = ["file", "smb", "afp", "nfs", "cifs", "ftp", "ftps", "sftp", "webdav", "webdavs",
                                       "dav", "davs", "vnc", "ssh", "telnet", "x-man-page", "help", "applescript"]
    static let quiet: Set<String> = ["mailto", "tel", "sms", "facetime", "facetime-audio"]
    /// Site and scheme pairs you said yes to, until Kea quits.
    private static var allowed: Set<String> = []

    static func open(_ url: URL, from tab: WebTab) {
        let app = AppModel.shared
        let scheme = url.scheme?.lowercased() ?? ""
        if blocked.contains(scheme) {
            app.toast("Kea doesn’t open \(scheme): links from web pages")
            return
        }
        guard let handler = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            app.toast("No app on this Mac opens \(scheme): links")
            return
        }
        let name = FileManager.default.displayName(atPath: handler.path).replacingOccurrences(of: ".app", with: "")
        let site = tab.url?.host ?? "This page"
        let key = site + "|" + scheme
        if quiet.contains(scheme) || allowed.contains(key) {
            NSWorkspace.shared.open(url)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Open \u{201C}\(name)\u{201D}?"
        alert.informativeText = "\(site) wants to open \(name)."
        alert.icon = NSWorkspace.shared.icon(forFile: handler.path)
        alert.addButton(withTitle: "Open \(name)")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Always allow \(site) to open \(name) until Kea quits"
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on { allowed.insert(key) }
            NSWorkspace.shared.open(url)
        }
        if ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1" {
            lastAsked = "\(alert.messageText) \(alert.informativeText)"
            return
        }
        if let window = tab.webView.window { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }

    /// For tests: what Kea would have asked.
    static var lastAsked = ""
}
