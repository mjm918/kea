import AppKit
import WebKit

/// Kea with the user's other Apple devices: AirPlay a page's video to a TV, hand the open page to an
/// iPhone or iPad (Handoff), and send it with AirDrop or the Share menu.
@MainActor
enum Devices {
    // MARK: AirPlay

    /// Shows the AirPlay picker for the page's video: the one playing, else the largest on screen.
    static func cast(_ tab: WebTab) async {
        let answer = await tab.webView.run("""
            const videos = [...document.querySelectorAll('video')].filter(v => v.offsetWidth > 0 || !v.paused);
            if (!videos.length) return 'none';
            const video = videos.find(v => !v.paused) || videos.sort((a, b) => b.offsetWidth * b.offsetHeight - a.offsetWidth * a.offsetHeight)[0];
            if (!video.webkitShowPlaybackTargetPicker) return 'unsupported';
            video.webkitShowPlaybackTargetPicker();
            return 'shown';
            """).stringValue
        switch answer {
        case "shown": break
        case "none":
            ask("No video on this page", "AirPlay sends a page’s video to an Apple TV or a TV with AirPlay. To show the whole page on a TV, mirror your screen.")
        default:
            ask("This video can’t be sent with AirPlay", "The site does not allow it. To show the whole page on a TV, mirror your screen.")
        }
    }

    /// The Mac's own screen mirroring, in System Settings › Displays.
    static func mirrorScreen() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    private static func ask(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "Mirror Screen…")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn { mirrorScreen() }
    }

    // MARK: Share and AirDrop

    /// The Mac's Share menu for the page (AirDrop, Messages, Mail, Notes and more), under the address.
    static func share(_ tab: WebTab, in browser: BrowserModel) {
        guard let url = tab.url, let view = browser.window?.contentView else { return }
        let picker = NSSharingServicePicker(items: [url])
        let y = view.isFlipped ? browser.stripHeight : view.bounds.height - browser.stripHeight
        picker.show(relativeTo: CGRect(x: view.bounds.midX - 1, y: y - 1, width: 2, height: 2), of: view, preferredEdge: view.isFlipped ? .maxY : .minY)
    }

    static func airDrop(_ tab: WebTab) {
        guard let url = tab.url else { return }
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: [url]) else {
            AppModel.shared.toast("AirDrop is off on this Mac")
            return
        }
        service.perform(withItems: [url])
    }
}

extension BrowserModel {
    /// Handoff: the page on screen shows on the user's iPhone and iPad, ready to open in Safari there.
    func updateHandoff() {
        // A page in Ghost Mode is not offered to your other devices.
        guard AppModel.shared.settings.handoff, !ghost, let tab, let url = tab.url, ["http", "https"].contains(url.scheme ?? "") else {
            handoff?.invalidate()
            handoff = nil
            return
        }
        if handoff == nil {
            let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
            activity.isEligibleForHandoff = true
            handoff = activity
            window?.userActivity = activity
        }
        handoff?.webpageURL = url
        handoff?.title = tab.title
        if window?.isKeyWindow ?? false { handoff?.becomeCurrent() }
    }
}
