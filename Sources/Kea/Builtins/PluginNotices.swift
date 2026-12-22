import AppKit
import KeaCore
import UserNotifications

/// Notifications a plugin asked for (`kea.notify`). They show under the plugin's own name, so it is
/// always clear who is speaking. A click brings Kea forward on that plugin.
@MainActor
enum PluginNotices {
    private static var toldOff = false

    private static var testing: Bool { ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1" }

    static func post(_ notice: PluginNotice) {
        #if DEBUG
        DebugState.pluginNotes.append("\(notice.pluginName) | \(notice.title) | \(notice.body) | tag=\(notice.tag ?? "-") click=\(notice.handler != nil)")
        DebugState.pluginNotices.append(notice)
        // A test copy keeps them to itself, unless a check asks for the real thing.
        guard !testing || DebugState.realNotices else { return }
        #else
        guard !testing else { return }
        #endif
        WebNotifications.shared.takeClicks()
        let center = UNUserNotificationCenter.current()
        // macOS asks once whether Kea may show notifications at all; after that this only reads the answer.
        center.requestAuthorization(options: [.alert, .sound]) { allowed, _ in
            guard allowed else {
                Task { @MainActor in missed(notice) }
                return
            }
            let content = UNMutableNotificationContent()
            // The plugin's name is always there: as the title when it gave none, else on the line under it.
            content.title = notice.title.isEmpty ? notice.pluginName : notice.title
            content.subtitle = notice.title.isEmpty ? "" : notice.pluginName
            content.body = notice.body
            content.sound = .default
            content.userInfo = ["plugin": notice.pluginID, "handler": notice.handler ?? "", "stamp": notice.stamp]
            let id = "plugin-\(notice.pluginID)-" + (notice.tag ?? UUID().uuidString)
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    /// Notifications for Kea are off on this Mac: the words still reach the user, inside Kea.
    private static func missed(_ notice: PluginNotice) {
        let words = [notice.title, notice.body].filter { !$0.isEmpty }.joined(separator: ": ")
        AppModel.shared.toast("\(notice.pluginName): \(words)")
        guard !toldOff else { return }
        toldOff = true
        AppModel.shared.toast("Notifications for Kea are off. Turn them on in System Settings › Notifications.")
    }

    /// A plugin's notification was clicked: Kea comes forward. The plugin hears the click if it asked to
    /// and is still the same run; otherwise its page or its panel opens.
    static func clicked(_ pluginID: String, handler: String, stamp: String, comeForward: Bool = true) {
        let app = AppModel.shared
        if comeForward {
            NSApp.activate()
            app.browser.window?.makeKeyAndOrderFront(nil)
        }
        if !handler.isEmpty, app.host.invoke(pluginID: pluginID, handler: handler, stamp: stamp) { return }
        if let page = app.host.registry.panels(.page).first(where: { $0.0.pluginID == pluginID }) {
            app.openPluginPage(page.0.id)
        } else if let panel = app.host.registry.panels(.sidePanel).first(where: { $0.0.pluginID == pluginID }) {
            app.browser.showPanel(panel.0.id)
        }
    }
}
