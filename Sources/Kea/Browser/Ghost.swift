import AppKit
import KeaCore
import SwiftUI
import WebKit

/// Ghost Mode: tabs in a desk of their own that keeps nothing. Pages go into no history, and cookies,
/// logins, storage and cache live in memory only. Leaving Ghost Mode closes its tabs and forgets them.
extension BrowserModel {
    private var app: AppModel { AppModel.shared }
    var ghost: Bool { desk.isGhost }

    func toggleGhost() { ghost ? endGhost() : startGhost() }

    func startGhost() {
        let ghostDesk = app.ghostDesk ?? Desk(id: UUID().uuidString, name: "Ghost Mode", symbol: "eye.slash", usesDefaultStore: false, ghost: true)
        app.ghostDesk = ghostDesk
        deskBeforeGhost = deskID
        // A board or a question about one that is still open belongs to the desk you leave.
        boardOpen = false
        bookmarkOpen = false
        finishPick(nil)
        TabPeek.shared.hide(now: true)
        deskID = ghostDesk.id
        if ghostDesk.tabs.isEmpty { _ = newTab() }
        tab?.wake()
        app.toast("Ghost Mode: no history, cookies or session are kept")
    }

    /// Back to the desk you were on. When no other window is in Ghost Mode, its tabs close and all they
    /// kept goes with them.
    func endGhost(to next: Desk? = nil) {
        guard let ghostDesk = app.ghostDesk else { return }
        let back = next ?? app.desks.first { $0.id == deskBeforeGhost } ?? app.desks[0]
        deskBeforeGhost = nil
        // What was looked for on a page in Ghost Mode is forgotten too.
        findOpen = false
        find.text = ""
        TabPeek.shared.hide(now: true)
        deskID = back.id
        if !app.browsers.contains(where: { $0.deskID == ghostDesk.id }) {
            let count = ghostDesk.tabs.count
            for tab in ghostDesk.tabs { close(tab) }
            app.nests.forgetGhost(ghostDesk.id)
            app.ghostDesk = nil
            app.toast(count == 1 ? "Left Ghost Mode. Its tab is forgotten" : "Left Ghost Mode. Its \(count) tabs are forgotten")
        }
        tab?.wake()
        app.save()
    }
}

extension AppModel {
    /// The Ghost desk by its id. Without a word, unlike `ghostKeepsNothing`.
    func isGhost(_ desk: String) -> Bool { ghostDesk?.id == desk }

    /// All desks with tabs in them, the Ghost desk too.
    var openDesks: [Desk] { desks + [ghostDesk].compactMap { $0 } }

    /// True, and says so, when something is to be saved from Ghost Mode. What is saved there would stay on this Mac
    /// and could sync to the others, or be gone with the tabs when you thought it was kept.
    func ghostKeepsNothing(_ desk: String? = nil) -> Bool {
        guard let ghostDesk, (desk ?? browser.deskID) == ghostDesk.id else { return false }
        toast("Nothing is saved in Ghost Mode")
        return true
    }
}

final class GhostPlugin: NativePlugin {
    /// Its command. The File menu shows it, under New Window, where other browsers have theirs.
    static let command = "kea.ghost/toggle"

    func activate(_ ctx: PluginContext) {
        ctx.add(.toolbarItem, "button", order: 900, .toolbarItem(.init(title: "Ghost Mode", symbol: "eye.slash", help: "Ghost Mode (⇧⌘N)", placement: "trailing", native: "ghost")))
        ctx.add(.command, "toggle", order: 38, .command(.init(title: "Ghost Mode (Incognito)", subtitle: "Browse without keeping history, cookies or session", symbol: "eye.slash.fill", shortcut: "shift+cmd+n") {
            let browser = AppModel.shared.browser
            browser.commandBarOpen = false
            browser.toggleGhost()
        }))
        ctx.onUnload {
            for window in AppModel.shared.browsers where window.ghost { window.endGhost() }
        }
    }
}

/// A plain filled ghost: a round head, a wavy hem and two eyes cut out.
struct GhostShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
        var path = Path()
        path.move(to: p(0.08, 0.92))
        path.addLine(to: p(0.08, 0.46))
        path.addCurve(to: p(0.92, 0.46), control1: p(0.08, -0.02), control2: p(0.92, -0.02))
        path.addLine(to: p(0.92, 0.92))
        // The hem: three soft feet, right to left.
        let feet: [CGFloat] = [0.92, 0.64, 0.36, 0.08]
        for i in 0..<3 {
            let from = feet[i], to = feet[i + 1], mid = (from + to) / 2
            path.addQuadCurve(to: p(mid, 0.84), control: p((from + mid) / 2, 1.0))
            path.addQuadCurve(to: p(to, 0.92), control: p((mid + to) / 2, 1.0))
        }
        path.closeSubpath()
        path.addEllipse(in: CGRect(origin: p(0.29, 0.34), size: CGSize(width: rect.width * 0.14, height: rect.height * 0.19)))
        path.addEllipse(in: CGRect(origin: p(0.57, 0.34), size: CGSize(width: rect.width * 0.14, height: rect.height * 0.19)))
        return path
    }
}

struct GhostIcon: View {
    var size: CGFloat = 15

    var body: some View {
        GhostShape()
            .fill(style: FillStyle(eoFill: true))
            .frame(width: size * 0.88, height: size)
            .accessibilityHidden(true)
    }
}

/// The toolbar's Ghost Mode switch, between the shield and the camera.
struct GhostButton: View {
    @Environment(\.browser) private var browser
    @Environment(\.chrome) private var chrome

    var body: some View {
        let on = browser.ghost
        Button { withAnimation(.snappy) { browser.toggleGhost() } } label: {
            GhostIcon(size: 15)
                .foregroundStyle(chrome.ink.opacity(on ? 1 : 0.86))
                .frame(width: 26, height: 26)
                .background(on ? chrome.ink.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(on ? "Leave Ghost Mode and forget its tabs (⇧⌘N)" : "Ghost Mode (incognito): browse without keeping history, cookies or session (⇧⌘N)")
        .accessibilityLabel("Ghost Mode")
        .accessibilityValue(on ? "On" : "Off")
    }
}
