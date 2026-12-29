import AppKit
import KeaCore
import Observation
import SwiftUI

/// Kea as the Mac's default browser: links in Mail, Messages and other apps open here. Kea can only ask.
/// macOS puts its own question on the screen, and the person answers that one.
@MainActor
@Observable
final class DefaultBrowser {
    static let shared = DefaultBrowser()

    private(set) var isDefault = false
    /// The app that opens links now, by name.
    private(set) var current = ""
    /// The bar that asks is on the screen.
    private(set) var asking = false
    /// macOS did not take it, in words for Settings.
    private(set) var trouble: String?

    @ObservationIgnored private var watching = false
    private var app: AppModel { .shared }

    /// Only a Kea in an Applications folder. A copy that runs from a disk image or a build folder will be gone one day,
    /// and links would open nowhere.
    let possible: Bool = {
        let folder = Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent().path
        return Bundle.main.bundleIdentifier == AppInfo.bundleID
            && ["/Applications", NSHomeDirectory() + "/Applications"].contains { folder == $0 || folder.hasPrefix($0 + "/") }
    }()

    /// - Parameter first: Kea was never started on this Mac before.
    func start(first: Bool) {
        if first { app.settings.defaultAskLast = Date().timeIntervalSince1970; app.save() }
        guard !watching else { return }
        watching = true
        // Changed in System Settings, or in macOS's own question: Kea knows when the person is back.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DefaultBrowser.shared.look() }
        }
        // Not in the first moment, while the window is still filling.
        Task { try? await Task.sleep(for: .seconds(3)); look() }
    }

    /// Reads who opens links now, and asks when it is time to.
    func look() {
        refresh()
        if isDefault { asking = false; return }
        let settings = app.settings
        if possible, DefaultAsk.due(times: settings.defaultAskTimes, last: settings.defaultAskLast, now: Date().timeIntervalSince1970) { asking = true }
    }

    func refresh() {
        let apps = ["http://example.com", "https://example.com"].map { NSWorkspace.shared.urlForApplication(toOpen: URL(string: $0)!) }
        isDefault = apps.allSatisfy { $0.flatMap(Bundle.init(url:))?.bundleIdentifier == AppInfo.bundleID }
        current = apps[1].map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? ""
        if isDefault { trouble = nil }
    }

    func notNow() {
        asking = false
        app.settings.defaultAskTimes += 1
        app.settings.defaultAskLast = Date().timeIntervalSince1970
        app.save()
    }

    /// Has macOS ask. Keeping the other browser there counts as a "Not Now".
    /// - Parameter say: tell how it went in the window. For the menu, which is gone by then.
    func make(say: Bool = false) {
        guard possible else { return }
        if asking { notNow() }
        trouble = nil
        Task {
            var said: Error?
            for scheme in ["http", "https"] {
                // macOS changes both with one question. The second is only for when it did not.
                refresh()
                if isDefault { break }
                if scheme == "https", said != nil { break }
                do { try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme) } catch { said = error }
            }
            refresh()
            if isDefault, say { app.toast("Kea is your default browser now.") }
            guard !isDefault, let said else { return }
            // A no is an answer, not a problem.
            let outer = said as NSError, inner = outer.userInfo[NSUnderlyingErrorKey] as? NSError
            if ![outer.code, inner?.code ?? 0].contains(where: { $0 == NSUserCancelledError || $0 == -128 }) {
                trouble = "macOS did not change it. Pick Kea in System Settings › Desktop & Dock › Default web browser."
                if say, let trouble { app.toast(trouble) }
            }
        }
    }

    #if DEBUG
    /// A test copy is never in Applications, so it shows the bar only when told to.
    func testAsk(_ on: Bool) { refresh(); asking = on }
    #endif
}

/// Asks at the bottom of the window. Never in Ghost Mode, and not while another bar wants an answer.
struct DefaultBrowserBar: View {
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            KeaMark().frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("Make Kea your default browser?").font(theme.font()).foregroundStyle(theme.ink)
                Text("Links from your other apps will open here.")
                    .font(theme.font(-2)).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Not Now") { DefaultBrowser.shared.notNow() }.buttonStyle(BarButtonStyle())
            Button("Make Default") { DefaultBrowser.shared.make() }.buttonStyle(BarButtonStyle(main: true))
        }
        .padding(.leading, 12).padding(.trailing, 10).padding(.vertical, 9)
        .frame(maxWidth: 540)
        .panelSurface(radius: 14)
    }
}

/// The first row in Settings › General.
struct DefaultBrowserRow: View {
    private let model = DefaultBrowser.shared

    var body: some View {
        LabeledContent {
            if model.isDefault { Text("Kea").foregroundStyle(.secondary) }
            else { Button("Make Kea the Default") { model.make() }.disabled(!model.possible) }
        } label: {
            Text("Default browser")
            Text(detail)
        }
        .onAppear { model.refresh() }
    }

    private var detail: String {
        if model.isDefault { return "Links in Mail, Messages and other apps open in Kea." }
        if !model.possible { return "Move Kea to the Applications folder first." }
        if let trouble = model.trouble { return trouble }
        return model.current.isEmpty ? "Links in other apps do not open in Kea." : "Links in other apps open in \(model.current)."
    }
}
