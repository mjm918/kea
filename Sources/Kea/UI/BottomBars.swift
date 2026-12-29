import AppKit
import KeaCore
import SwiftUI

/// The things that float at the bottom of the page: the card for a risky step, the take-over bar,
/// plugins on trial, and short messages.
struct BottomBars: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let agents = app.agents
        let trials = app.store.trials.compactMap { app.host.record($0) }
        VStack(spacing: 10) {
            if let text = browser.toast { ToastBar(text: text) }
            if let tab = browser.tab, browser.popupNotice == tab.id {
                PopupBar(tab: tab).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let tab = browser.tab, tab.hangs {
                HungPageBar(tab: tab).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if DefaultBrowser.shared.asking, quiet {
                DefaultBrowserBar().transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if PasswordsWaiting.asking, !DefaultBrowser.shared.asking, quiet {
                PasswordsWaitingBar().transition(.move(edge: .bottom).combined(with: .opacity))
            }
            ForEach(trials) { record in
                TrialBar(record: record).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let approval = agents.approval, !agents.asksOnPage(in: browser) {
                ApprovalCard(approval: approval).id(approval.id).transition(.scale(scale: 0.96, anchor: .bottom).combined(with: .opacity))
            }
            if let cast = Casting.shared.session, let tab = browser.tab, cast.tab === tab {
                CastBar(session: cast).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if agents.humanCheckHost != nil {
                YourTurnCard().transition(.scale(scale: 0.96, anchor: .bottom).combined(with: .opacity))
            } else if agents.session != nil, needsBar {
                TakeOverBar().transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 16)
        .padding(.horizontal, 16)
        .animation(theme.spring, value: agents.approval)
        .animation(theme.spring, value: agents.session)
        .animation(theme.spring, value: agents.takenOver)
        .animation(theme.spring, value: agents.humanCheckHost)
        .animation(theme.spring, value: agents.waitingReason)
        .animation(theme.spring, value: browser.toast)
        .animation(theme.spring, value: browser.popupNotice)
        .animation(theme.spring, value: browser.tab?.hangs)
        .animation(theme.spring, value: DefaultBrowser.shared.asking)
        .animation(theme.spring, value: PasswordsWaiting.asking)
        .animation(theme.spring, value: Casting.shared.session?.tabID)
        .animation(theme.spring, value: Casting.shared.session?.state)
        .animation(theme.spring, value: trials.map(\.id))
    }

    /// The address bar says what the agent does, and so does the small picture when its page is out of sight. This bar
    /// comes when there is something to read (why it waits for you), or when a look has no address bar.
    private var needsBar: Bool {
        let agents = app.agents
        if agents.takenOver, agents.waitingReason != nil || agents.inBackground { return true }
        return !agents.inBackground && !app.host.registry.toolbarItems().contains { $0.1.native == "address" }
    }

    /// Nothing else at the bottom wants the person, so a question that can wait may show.
    private var quiet: Bool {
        let agents = app.agents
        return browser === app.browsers.first && !browser.ghost && browser.tab?.hangs != true && browser.popupNotice == nil
            && app.store.trials.isEmpty && agents.approval == nil && agents.session == nil && agents.humanCheckHost == nil
            && Casting.shared.session == nil
    }
}

/// A short message that goes away by itself.
struct ToastBar: View {
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        Text(text)
            .font(theme.font()).foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .panelSurface(radius: 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Says that Kea stopped a pop-up on this page, and lets the user open it after all.
struct PopupBar: View {
    let tab: WebTab
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme

    var body: some View {
        let address = tab.stoppedPopups.last(where: { $0 != nil }) ?? nil
        HStack(spacing: 12) {
            Image(systemName: "hand.raised.fill").foregroundStyle(theme.ink2)
            VStack(alignment: .leading, spacing: 1) {
                Text("Kea stopped a pop-up").font(theme.font()).foregroundStyle(theme.ink)
                Text(address?.host.map { "It wanted to open \($0)." } ?? "This page tried to open a new window.")
                    .font(theme.font(-2)).foregroundStyle(theme.ink2).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            if address != nil {
                Button("Open It") {
                    browser.hidePopupNotice()
                    tab.openStoppedPopup()
                }
                .buttonStyle(BarButtonStyle())
            }
            Button { browser.hidePopupNotice() } label: { Image(systemName: "xmark") }
                .buttonStyle(IconButtonStyle(tint: theme.ink2, size: 24, iconSize: 11)).help("Close")
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 9)
        .frame(maxWidth: 460)
        .panelSurface(radius: 14)
    }
}

/// Shows who is working in the page, and lets the user take it over or stop it.
struct TakeOverBar: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let agents = app.agents
        HStack(spacing: 12) {
            if agents.takenOver {
                Image(systemName: "hand.raised.fill").foregroundStyle(theme.ink.opacity(0.8))
                Text(agents.waitingReason ?? "You have the page. \(agents.session ?? "The agent") is waiting.")
                    .font(theme.font()).foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button("Stop") { agents.stopAll() }.buttonStyle(BarButtonStyle())
                if agents.inBackground, let tab = agents.workingTab {
                    Button("Show the Page") { browser.select(tab) }.buttonStyle(BarButtonStyle())
                }
                Button("Hand Back") { agents.handBack() }.buttonStyle(BarButtonStyle(main: true))
            } else {
                ZStack {
                    if agents.activity.isEmpty {
                        Image(systemName: "cursorarrow.rays").foregroundStyle(theme.ink.opacity(0.8))
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(agents.session ?? "An agent") is working here")
                        .font(theme.font()).foregroundStyle(theme.ink)
                    Text(agents.activity.isEmpty ? "Click or type in the page to take over. Esc twice stops it." : agents.activity)
                        .font(theme.font(-2)).foregroundStyle(theme.ink2).lineLimit(1)
                }
                Spacer(minLength: 12)
                Button("Stop") { agents.stopAll() }.buttonStyle(BarButtonStyle())
            }
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 9)
        .frame(maxWidth: 520)
        .panelSurface(radius: 14)
    }
}

/// A site asks whether the visitor is human. Kea never answers these for anyone: the user passes the
/// check, then hands the page back.
struct YourTurnCard: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let agents = app.agents
        let host = agents.humanCheckHost ?? "This site"
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(theme.ink)
                .frame(width: 36, height: 36)
                .background(theme.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                Text("Your turn").font(theme.font(1, weight: .semibold)).foregroundStyle(theme.ink)
                Text("\(host) wants to check that you’re human. Kea never answers these for anyone, \(agents.session.map { $0.prefix(1).lowercased() + $0.dropFirst() } ?? "the Assistant") included. Pass it, then hand the page back.")
                    .font(theme.font()).foregroundStyle(theme.ink.opacity(0.85))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let task = agents.pausedTask {
                    Text("Paused task: \(task)")
                        .font(theme.font(-1)).foregroundStyle(theme.ink.opacity(0.6)).lineLimit(2)
                }
                HStack(spacing: 8) {
                    Spacer()
                    Button("Stop the Task") { agents.stopAll() }.buttonStyle(BarButtonStyle())
                    if agents.inBackground {
                        Button("Show the Page") { if let tab = agents.workingTab { browser.select(tab) } }.buttonStyle(BarButtonStyle())
                    }
                    Button { agents.handBack() } label: {
                        HStack(spacing: 5) { Text("Hand Back"); Text("⌘↩").fontWeight(.regular) }
                    }
                    .buttonStyle(BarButtonStyle(main: true))
                    .keyboardShortcut(.return, modifiers: .command)
                }
                .padding(.top, 8)
            }
        }
        .padding(.leading, 18).padding(.trailing, 16).padding(.top, 16).padding(.bottom, 14)
        .frame(width: 500, alignment: .leading)
        .panelSurface(radius: 16)
    }
}

/// A risky step, waiting for the user. Only a real click here answers it.
struct ApprovalCard: View {
    let approval: AgentGate.Approval
    /// For the first moment it takes no clicks: it may have come up right under your mouse.
    @State private var ready = false
    private let app = AppModel.shared
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(approval.who) is asking").font(theme.font(-2, weight: .medium)).foregroundStyle(theme.ink2)
            Text(approval.title).font(theme.font(2, weight: .semibold, title: true)).foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(approval.reason).font(theme.font()).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                // It asks about a page you do not see now: have a look first.
                if approval.onPage, app.agents.inBackground, let tab = app.agents.workingTab {
                    Button("Show the Page") { browser.select(tab) }.buttonStyle(BarButtonStyle())
                }
                Spacer()
                Button("Don’t Allow") { app.agents.answer(approval.id, allow: false) }.buttonStyle(BarButtonStyle())
                if approval.canRemember {
                    Button("Always Allow") { app.agents.answer(approval.id, .always) }.buttonStyle(BarButtonStyle())
                        .help("Don’t ask again when \(approval.who.prefix(1).lowercased() + approval.who.dropFirst()) connects. Risky steps still ask.")
                }
                Button(approval.allowLabel) { app.agents.answer(approval.id, allow: true) }.buttonStyle(BarButtonStyle(main: true))
            }
            .padding(.top, 6)
            .allowsHitTesting(ready)
        }
        .task {
            try? await Task.sleep(for: .milliseconds(600))
            ready = !Task.isCancelled
        }
        .padding(16)
        .frame(width: 440, alignment: .leading)
        .panelSurface()
    }
}

/// A plugin or look that is live but not kept yet.
struct TrialBar: View {
    let record: PluginRecord
    private let app = AppModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let manifest = record.manifest
        let reads = manifest.permissions.compactMap { PluginPermission(rawValue: $0)?.plainWords }
        HStack(spacing: 12) {
            Image(systemName: manifest.kind == "look" ? "paintpalette" : "puzzlepiece.extension").foregroundStyle(theme.ink2)
            VStack(alignment: .leading, spacing: 1) {
                Text(manifest.kind == "look" ? "Trying the look “\(manifest.name)”" : "Trying “\(manifest.name)”")
                    .font(theme.font()).foregroundStyle(theme.ink)
                Text(detail(reads: reads, hosts: manifest.hosts, origin: record.origin))
                    .font(theme.font(-2)).foregroundStyle(theme.ink2).lineLimit(2)
            }
            Spacer(minLength: 12)
            Button("Undo") {
                app.store.undo(record.id)
                if app.host.record(record.id) == nil { app.setPageAccess(record.manifest, allow: nil) }
            }
            .buttonStyle(BarButtonStyle())
            Button("Keep") { keep() }.buttonStyle(BarButtonStyle(main: true))
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 9)
        .frame(maxWidth: 560)
        .panelSurface(radius: 14)
    }

    private func detail(reads: [String], hosts: [String], origin: PluginOrigin) -> String {
        var parts = [origin.plainWords]
        if record.manifest.kind != "look" { parts.append("Can use: " + (reads.isEmpty ? "nothing outside itself" : reads.joined(separator: "; "))) }
        if !hosts.isEmpty { parts.append("Sends to: " + hosts.joined(separator: ", ")) }
        return parts.joined(separator: ". ") + "."
    }

    private func keep() {
        app.store.keep(record.id)
        if record.manifest.kind == "look", let look = record.manifest.look { app.useLook(look.id, record: false) }
    }
}
