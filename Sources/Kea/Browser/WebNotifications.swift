import AppKit
import KeaCore
import WebKit
import UserNotifications
import ObjectiveC

/// Website notifications: a page calls `new Notification(...)` and a Mac notification shows.
///
/// WebKit gives apps no published way to show these: without one, a page's notifications go nowhere.
/// It does have an older C interface, the one Safari itself grew up on. Kea looks each call up by name
/// when it starts, and if any is missing it leaves notifications off, so sites are simply told "no".
@MainActor
final class WebNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = WebNotifications()

    private typealias Ref = OpaquePointer
    private let lib = dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_NOW)

    /// One set of page processes and WebKit's notification manager for it. Every tab has its own set, except one a
    /// page opened, and WebKit frees the manager together with the set, when its last tab closes. So the manager is
    /// only handed out while the set is there: calling a freed one ends Kea.
    private final class Source {
        private weak var pool: WKProcessPool?
        private let ref: Ref
        var manager: Ref? { pool == nil ? nil : ref }

        init(_ pool: WKProcessPool, _ ref: Ref) { self.pool = pool; self.ref = ref }
        func isFor(_ other: WKProcessPool) -> Bool { pool === other }
    }

    /// By a number that WebKit hands back with each call, so Kea knows which manager is asking.
    private var sources: [Int: Source] = [:]
    private var lastSource = 0
    /// Notifications on screen: WebKit's number, the manager it came through, and the site.
    private var shown: [UInt64: (source: Source, host: String)] = [:]
    private var askedMac = false

    /// True when this WebKit has every call Kea needs.
    private(set) lazy var works: Bool = Self.names.allSatisfy { dlsym(lib, $0) != nil }

    private static let names = [
        "WKNotificationManagerSetProvider", "WKNotificationCopyTitle", "WKNotificationCopyBody", "WKNotificationGetID",
        "WKNotificationGetSecurityOrigin", "WKSecurityOriginCopyHost", "WKSecurityOriginCopyProtocol", "WKStringCopyCFString",
        "WKStringCreateWithCFString", "WKRelease", "WKNotificationManagerProviderDidShowNotification",
        "WKNotificationManagerProviderDidClickNotification", "WKNotificationManagerProviderDidCloseNotifications",
        "WKMutableDictionaryCreate", "WKDictionarySetItem", "WKBooleanCreate", "WKArrayCreate", "WKUInt64Create",
    ]

    private func call<T>(_ name: String, as type: T.Type) -> T { unsafeBitCast(dlsym(lib, name), to: type) }

    // MARK: Setting up

    /// Tells WebKit that Kea shows the notifications of this tab's pages. Once for each set of page processes.
    func install(for view: WKWebView) {
        let pool = view.configuration.processPool
        guard works, !sources.values.contains(where: { $0.isFor(pool) }) else { return }
        let getter = NSSelectorFromString("_notificationManagerForTesting")
        guard pool.responds(to: getter), let method = class_getInstanceMethod(type(of: pool), getter) else { return }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Ref?
        guard let manager = unsafeBitCast(method_getImplementation(method), to: Getter.self)(pool, getter) else { return }
        // Those of closed tabs are done with.
        sources = sources.filter { $0.value.manager != nil }
        lastSource += 1
        sources[lastSource] = Source(pool, manager)

        // WebKit's "provider": a version number, a pointer it gives back with every call (here the source's number),
        // then seven calls it makes. Built by hand so every field sits exactly where the C layout has it. WebKit
        // keeps a copy.
        let memory = UnsafeMutableRawPointer.allocate(byteCount: 72, alignment: 8)
        defer { memory.deallocate() }
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: 72)
        typealias Show = @convention(c) (Ref?, Ref?, UnsafeRawPointer?) -> Void
        typealias One = @convention(c) (Ref?, UnsafeRawPointer?) -> Void
        typealias Permissions = @convention(c) (UnsafeRawPointer?) -> Ref?
        let show: Show = { _, notification, from in
            let number = Int(bitPattern: from)
            MainActor.assumeIsolated { WebNotifications.shared.show(notification, from: number) }
        }
        let cancel: One = { notification, _ in MainActor.assumeIsolated { WebNotifications.shared.cancel(notification) } }
        let nothing: One = { _, _ in }
        let permissions: Permissions = { _ in MainActor.assumeIsolated { WebNotifications.shared.permissions() } }
        memory.storeBytes(of: Int32(0), toByteOffset: 0, as: Int32.self)
        memory.storeBytes(of: lastSource, toByteOffset: 8, as: Int.self)
        let calls = [unsafeBitCast(show, to: UnsafeRawPointer.self), unsafeBitCast(cancel, to: UnsafeRawPointer.self),
                     unsafeBitCast(nothing, to: UnsafeRawPointer.self), unsafeBitCast(nothing, to: UnsafeRawPointer.self),
                     unsafeBitCast(nothing, to: UnsafeRawPointer.self), unsafeBitCast(permissions, to: UnsafeRawPointer.self),
                     unsafeBitCast(nothing, to: UnsafeRawPointer.self)]
        for (index, pointer) in calls.enumerated() { memory.storeBytes(of: pointer, toByteOffset: 16 + index * 8, as: UnsafeRawPointer.self) }
        call("WKNotificationManagerSetProvider", as: (@convention(c) (Ref?, UnsafeRawPointer?) -> Void).self)(manager, memory)
        if UNUserNotificationCenter.current().delegate == nil { UNUserNotificationCenter.current().delegate = self }
    }

    // MARK: What WebKit asks

    private func text(_ ref: Ref?) -> String {
        guard let ref else { return "" }
        let copy = call("WKStringCopyCFString", as: (@convention(c) (CFAllocator?, Ref?) -> Unmanaged<CFString>?).self)
        let value = copy(nil, ref)?.takeRetainedValue() as String? ?? ""
        release(ref)
        return value
    }

    private func release(_ ref: Ref?) { call("WKRelease", as: (@convention(c) (Ref?) -> Void).self)(ref) }

    private func string(_ value: String) -> Ref? {
        call("WKStringCreateWithCFString", as: (@convention(c) (CFString) -> Ref?).self)(value as CFString)
    }

    /// A page made a notification.
    private func show(_ notification: Ref?, from number: Int) {
        guard let notification else { return }
        typealias Copy = @convention(c) (Ref?) -> Ref?
        let id = call("WKNotificationGetID", as: (@convention(c) (Ref?) -> UInt64).self)(notification)
        let title = text(call("WKNotificationCopyTitle", as: Copy.self)(notification))
        let body = text(call("WKNotificationCopyBody", as: Copy.self)(notification))
        let origin = call("WKNotificationGetSecurityOrigin", as: Copy.self)(notification)
        let host = text(call("WKSecurityOriginCopyHost", as: Copy.self)(origin)).lowercased()
        let scheme = text(call("WKSecurityOriginCopyProtocol", as: Copy.self)(origin))
        // The port is read when this WebKit can tell it. Without it, a page on an odd port simply gets no banner.
        let port = dlsym(lib, "WKSecurityOriginGetPort").map { unsafeBitCast($0, to: (@convention(c) (Ref?) -> UInt16).self)(origin) } ?? 0
        // Only a site you said yes to. WebKit checks too; this is Kea's own gate.
        guard SitePermissions.saved(.notifications, site: SiteOrigin.key(scheme: scheme, host: host, port: Int(port))) == true,
              let source = sources[number], let manager = source.manager else { return }
        shown[id] = (source, host)
        #if DEBUG
        DebugState.webNotes.append("\(host): \(title) | \(body)")
        #endif
        if ProcessInfo.processInfo.environment["KEA_UI_TEST"] != "1" {
            let content = UNMutableNotificationContent()
            content.title = String(title.prefix(120))
            content.subtitle = host
            content.body = String(body.prefix(400))
            content.sound = .default
            content.userInfo = ["web": NSNumber(value: id), "host": host]
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "web-\(id)", content: content, trigger: nil))
        }
        call("WKNotificationManagerProviderDidShowNotification", as: (@convention(c) (Ref?, UInt64) -> Void).self)(manager, id)
    }

    /// The page took its notification back (`notification.close()`).
    private func cancel(_ notification: Ref?) {
        guard let notification else { return }
        let id = call("WKNotificationGetID", as: (@convention(c) (Ref?) -> UInt64).self)(notification)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["web-\(id)"])
        closed(id)
    }

    private func closed(_ id: UInt64) {
        // Its tab is closed: no page is left to tell.
        guard let manager = shown.removeValue(forKey: id)?.source.manager else { return }
        typealias MakeNumber = @convention(c) (UInt64) -> Ref?
        typealias MakeArray = @convention(c) (UnsafeMutablePointer<Ref?>?, Int) -> Ref?
        var number = call("WKUInt64Create", as: MakeNumber.self)(id)
        let array = call("WKArrayCreate", as: MakeArray.self)(&number, 1)
        call("WKNotificationManagerProviderDidCloseNotifications", as: (@convention(c) (Ref?, Ref?) -> Void).self)(manager, array)
        release(array)
        release(number)
    }

    /// Every site you answered, so a page knows its standing (`Notification.permission`) without asking again.
    private func permissions() -> Ref? {
        let dictionary = call("WKMutableDictionaryCreate", as: (@convention(c) () -> Ref?).self)()
        let set = call("WKDictionarySetItem", as: (@convention(c) (Ref?, Ref?, Ref?) -> Bool).self)
        let flag = call("WKBooleanCreate", as: (@convention(c) (Bool) -> Ref?).self)
        for answer in SitePermissions.answers where answer.kind == .notifications {
            // Each answer is for one origin: a secure site by its name, anything else with its scheme and port.
            let key = string(SiteOrigin.origin(of: answer.site)), value = flag(answer.allow)
            _ = set(dictionary, key, value)
            release(key)
            release(value)
        }
        return dictionary
    }

    // MARK: The Mac's side

    /// Clicks on Kea's own banners (new mail) come here too, also when no site has asked for notifications yet.
    func takeClicks() {
        if UNUserNotificationCenter.current().delegate == nil { UNUserNotificationCenter.current().delegate = self }
    }

    /// Asks macOS once whether Kea may show notifications at all. Sites are asked one by one, by Kea.
    func askMac() {
        guard !askedMac, ProcessInfo.processInfo.environment["KEA_UI_TEST"] != "1" else { return }
        askedMac = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if let mail = (info["mail"] as? NSNumber)?.int64Value {
            let action = response.actionIdentifier
            guard action != UNNotificationDismissActionIdentifier else { return }
            let ids = (info["mails"] as? [NSNumber])?.map(\.int64Value) ?? [mail]
            let typed = (response as? UNTextInputNotificationResponse)?.userText ?? ""
            await MainActor.run { MailNotices.answered(action, ids: ids, typed: typed) }
            return
        }
        if let plugin = info["plugin"] as? String {
            guard response.actionIdentifier != UNNotificationDismissActionIdentifier else { return }
            let handler = info["handler"] as? String ?? "", stamp = info["stamp"] as? String ?? ""
            await MainActor.run { PluginNotices.clicked(plugin, handler: handler, stamp: stamp) }
            return
        }
        guard let id = (info["web"] as? NSNumber)?.uint64Value, let host = info["host"] as? String else { return }
        let dismissed = response.actionIdentifier == UNNotificationDismissActionIdentifier
        await MainActor.run { WebNotifications.shared.answered(id, host: host, clicked: !dismissed) }
    }

    /// You clicked a site's notification: the page hears it, and its tab comes to the front.
    private func answered(_ id: UInt64, host: String, clicked: Bool) {
        if clicked, let entry = shown[id] {
            if let manager = entry.source.manager {
                call("WKNotificationManagerProviderDidClickNotification", as: (@convention(c) (Ref?, UInt64) -> Void).self)(manager, id)
            }
            let app = AppModel.shared
            for desk in app.desks {
                guard let tab = desk.tabs.first(where: { $0.url?.host?.lowercased() == host }) else { continue }
                NSApp.activate()
                app.browser.window?.makeKeyAndOrderFront(nil)
                if desk.id != app.browser.deskID { app.browser.switchDesk(to: desk.id) }
                app.browser.select(tab)
                break
            }
        }
        closed(id)
    }
}
