import AppKit
import KeaCore
import SwiftUI
import WebKit

/// What a site can ask to use. Kea asks you the first time, and remembers your answer for that site.
enum SiteAccess: String, CaseIterable, Identifiable {
    case camera, microphone, location, screen, notifications

    var id: String { rawValue }

    var name: String {
        switch self {
        case .camera: "Camera"
        case .microphone: "Microphone"
        case .location: "Location"
        case .screen: "Screen Sharing"
        case .notifications: "Notifications"
        }
    }

    /// As in "meet.google.com wants to use your camera".
    var wants: String {
        switch self {
        case .camera: "use your camera"
        case .microphone: "use your microphone"
        case .location: "know where you are"
        case .screen: "share your screen"
        case .notifications: "send you notifications"
        }
    }

    var symbol: String {
        switch self {
        case .camera: "video.fill"
        case .microphone: "mic.fill"
        case .location: "location.fill"
        case .screen: "rectangle.inset.filled.on.rectangle"
        case .notifications: "bell.fill"
        }
    }
}

@MainActor
enum SitePermissions {
    /// One remembered answer, as Settings › Sites lists it.
    struct Answer: Identifiable, Equatable {
        /// The site's origin, as `SiteOrigin.key` names it: "example.com", or "http://localhost:3000".
        let site: String
        let kind: SiteAccess
        let allow: Bool
        var id: String { kind.rawValue + "|" + site }
    }

    static func key(_ kind: SiteAccess, _ site: String) -> String { kind.rawValue + "|" + site.lowercased() }

    /// The name this origin's answers are kept under: scheme, name and port, so another port on the same
    /// machine, or the same name over plain http, is asked for itself.
    static func site(_ origin: WKSecurityOrigin) -> String {
        SiteOrigin.key(scheme: origin.protocol, host: origin.host, port: origin.port)
    }

    static func saved(_ kind: SiteAccess, site: String) -> Bool? {
        switch AppModel.shared.settings.sitePermissions[key(kind, site)] {
        case "allow": true
        case "deny": false
        default: nil
        }
    }

    /// Nil forgets the answer, so the site asks again.
    static func set(_ allow: Bool?, _ kind: SiteAccess, site: String) {
        AppModel.shared.settings.sitePermissions[key(kind, site)] = allow.map { $0 ? "allow" : "deny" }
        AppModel.shared.save()
    }

    static var answers: [Answer] {
        AppModel.shared.settings.sitePermissions.compactMap { key, value -> Answer? in
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let kind = SiteAccess(rawValue: parts[0]) else { return nil }
            return Answer(site: parts[1], kind: kind, allow: value == "allow")
        }
        .sorted { ($0.site, $0.kind.rawValue) < ($1.site, $1.kind.rawValue) }
    }

    /// Whether the site may use these, asking you unless you answered before.
    /// - Parameter always: ask every time and remember only a "no" (screen sharing: what to share is picked each time).
    static func allowed(_ kinds: [SiteAccess], origin: WKSecurityOrigin, mainFrame: Bool, tab: WebTab, always: Bool = false) async -> Bool {
        let host = origin.host.lowercased()
        let site = site(origin)
        let page = tab.webView.url?.host?.lowercased() ?? ""
        // A frame from another site inside the page is asked about every time, with both names shown.
        let inside = !mainFrame && site != SiteOrigin.key(tab.webView.url)
        let remembers = !site.isEmpty && !inside && !tab.desk.isGhost
        if remembers {
            let said = kinds.map { saved($0, site: site) }
            if said.contains(false) { return false }
            if !always, said.allSatisfy({ $0 == true }) { return true }
        }
        #if DEBUG
        // Tests answer without the sheet.
        if let answer = DebugState.permissionAnswer {
            DebugState.permissionAsked.append("\(site): \(kinds.map(\.rawValue).joined(separator: "+"))")
            if answer.hasSuffix("!"), remembers { for kind in kinds { set(answer.hasPrefix("allow"), kind, site: site) } }
            return answer.hasPrefix("allow")
        }
        #endif
        guard let window = tab.webView.window else { return false }
        // An agent never answers this for you.
        tab.browser?.pageDialogOpened("The site asks for \(kinds.map(\.name).joined(separator: " and ")).")

        let alert = NSAlert()
        let who = host.isEmpty ? "This page" : site
        let what = kinds.map(\.wants)
        let wants = what.count == 2 && what[0].hasPrefix("use your") && what[1].hasPrefix("use your")
            ? what[0] + " and " + what[1].dropFirst("use your ".count)
            : what.joined(separator: " and ")
        alert.messageText = "\(who) wants to \(wants)"
        var lines: [String] = []
        if inside, !page.isEmpty { lines.append("It is a part of the page from \(page).") }
        if kinds == [.screen] { lines.append("You pick the screen or window next.") }
        if remembers { lines.append("You can change your answer in Settings › Sites.") }
        alert.informativeText = lines.joined(separator: " ")
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don’t Allow")
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        if remembers {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = always ? "Never allow this site" : "Remember for this site"
            alert.suppressionButton?.state = always ? .off : .on
        }
        let allow = await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
        if remembers, alert.suppressionButton?.state == .on {
            // For screen sharing the box means "never": an Allow is not kept.
            if !always { for kind in kinds { set(allow, kind, site: site) } } else if !allow { for kind in kinds { set(false, kind, site: site) } }
        }
        return allow
    }
}

/// Settings › Sites: every answer Kea remembers, with a way to change or forget it.
struct SitesPane: View {
    private let app = AppModel.shared

    var body: some View {
        let answers = SitePermissions.answers
        Form {
            Section {
                if answers.isEmpty {
                    Text("None yet. Kea asks the first time a site wants your camera, microphone, location or notifications, and keeps your answer here.")
                        .foregroundStyle(.secondary)
                }
                ForEach(answers) { answer in
                    HStack(spacing: 10) {
                        Image(systemName: answer.kind.symbol).frame(width: 18).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(answer.site)
                            Text(answer.kind.name).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: Binding(get: { answer.allow }, set: { SitePermissions.set($0, answer.kind, site: answer.site) })) {
                            Text("Allow").tag(true)
                            Text("Don’t Allow").tag(false)
                        }
                        .labelsHidden()
                        .fixedSize()
                        Button("Forget") { SitePermissions.set(nil, answer.kind, site: answer.site) }
                            .controlSize(.small)
                            .help("The site asks again next time")
                    }
                }
            } header: {
                Text("What sites may use")
            } footer: {
                Text("Screen sharing is asked every time. macOS also asks once whether Kea itself may use the camera, microphone and your location.")
            }
        }
        .formStyle(.grouped)
    }
}
