import AppKit
import KeaCore

/// Links on a page that open another app (zoom:, slack:, mailto: …). Mail, phone and FaceTime links open
/// straight away; others ask first, naming the app; links that reach files or shares on other machines
/// (smb:, afp:, file: …) never open from a page.
@MainActor enum ExternalLinks {
    static let blocked: Set<String> = ["file", "smb", "afp", "nfs", "cifs", "ftp", "ftps", "sftp", "webdav", "webdavs",
                                       "dav", "davs", "vnc", "ssh", "telnet", "x-man-page", "help", "applescript"]
    static let quiet: Set<String> = ["mailto", "tel", "sms", "facetime", "facetime-audio"]
    /// The page or frame a link was clicked in: scheme, host and port.
    struct Origin {
        var scheme: String
        var host: String
        var port: Int
        var key: String { "\(scheme)://\(host):\(port)" }
    }

    /// Origin and scheme pairs you said yes to, until Kea quits. Only for links in the page itself.
    private static var allowed: Set<String> = []

    /// `origin` is the frame the link was clicked in. A link inside an embedded frame from another site
    /// (an ad, a widget) is named as that site, and always asks.
    static func open(_ url: URL, from tab: WebTab, origin: Origin? = nil, mainFrame: Bool = true) {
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
        let page = tab.url?.host ?? "This page"
        let frameHost = origin?.host.isEmpty == false ? origin!.host : page
        // A frame from another site speaks for itself, never for the page around it.
        let embedded = !mainFrame || !PublicSuffix.sameSite(frameHost, page)
        let site = embedded ? frameHost : page
        let key = (origin?.key ?? page) + "|" + scheme
        if quiet.contains(scheme) || (!embedded && allowed.contains(key)) {
            NSWorkspace.shared.open(url)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Open \u{201C}\(name)\u{201D}?"
        alert.informativeText = embedded ? "Something from \(frameHost), inside a page on \(page), wants to open \(name)."
                                         : "\(site) wants to open \(name)."
        alert.icon = NSWorkspace.shared.icon(forFile: handler.path)
        alert.addButton(withTitle: "Open \(name)")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = !embedded
        alert.suppressionButton?.title = "Always allow \(site) to open \(name) until Kea quits"
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            if !embedded, alert.suppressionButton?.state == .on { allowed.insert(key) }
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
