import AppKit
import KeaCore
import SwiftUI

/// Which pane Settings shows, and what the search field holds.
@MainActor @Observable
final class SettingsNav {
    static let shared = SettingsNav()
    var pane = "general"
    var search = ""
}

@MainActor
enum SettingsWindow {
    struct Pane: Identifiable {
        let id: String
        let title: String
        let symbol: String
        /// Words the search field also finds this pane by.
        let words: String
    }

    static let panes: [Pane] = [
        Pane(id: "general", title: "General", symbol: "gearshape.fill", words: "search engine new tab google start page colours version updates update install"),
        Pane(id: "looks", title: "Looks", symbol: "paintbrush.fill", words: "theme look glass colour color dark light"),
        Pane(id: "plugins", title: "Plugins", symbol: "puzzlepiece.extension.fill", words: "features history go back remove"),
        Pane(id: "agents", title: "Agents", symbol: "point.3.filled.connected.trianglepath.dotted", words: "mcp claude code codex cursor connect disconnect terminal"),
        Pane(id: "assistant", title: "Assistant", symbol: "sparkle", words: "claude api key model effort opus sonnet haiku"),
        Pane(id: "passwords", title: "Passwords", symbol: "key.fill", words: "passwords logins sign in accounts keychain import csv"),
        Pane(id: "privacy", title: "Privacy", symbol: "hand.raised.fill", words: "cookies site data website data clear browsing history cache sign out"),
        Pane(id: "blocking", title: "Ad Blocking", symbol: "shield.fill", words: "ads trackers easylist easyprivacy blocker sites"),
        Pane(id: "sites", title: "Sites", symbol: "checklist.checked", words: "permissions camera microphone location screen sharing notifications allow websites"),
        Pane(id: "casting", title: "TVs", symbol: "tv.fill", words: "cast casting chromecast google cast tv television video screen devices pair add airplay"),
        Pane(id: "mail", title: "Mail", symbol: "envelope.fill", words: "mail email inbox accounts gmail outlook hotmail icloud fastmail yahoo imap smtp app password signature trackers pictures codes unsubscribe undo send"),
    ]

    static func make() -> NSWindow {
        let host = NSHostingController(rootView: SettingsRoot())
        host.sizingOptions = []
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 880, height: 660))
        window.contentMinSize = NSSize(width: 720, height: 480)
        window.center()
        window.setFrameAutosaveName("KeaSettings")
        return window
    }

    static func select(_ pane: String, in window: NSWindow?) {
        // Older names still open the right pane.
        let id = ["models": "assistant"][pane] ?? pane
        if panes.contains(where: { $0.id == id }) { SettingsNav.shared.pane = id }
    }
}

/// Settings, like System Settings: panes in a sidebar with a search field, the open pane beside it.
private struct SettingsRoot: View {
    @Bindable private var nav = SettingsNav.shared
    private let app = AppModel.shared

    var body: some View {
        let needle = nav.search.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = SettingsWindow.panes.filter { needle.isEmpty || ($0.title + " " + $0.words).lowercased().contains(needle) }
        let current = SettingsWindow.panes.first { $0.id == nav.pane } ?? SettingsWindow.panes[0]
        NavigationSplitView {
            List(selection: Binding(get: { nav.pane }, set: { if let id = $0 { nav.pane = id } })) {
                ForEach(shown) { pane in
                    Label(pane.title, systemImage: pane.symbol)
                        .badge(pane.id == "plugins" ? app.host.records.filter { $0.manifest.kind == "feature" }.count : 0)
                        .tag(pane.id)
                }
            }
            .searchable(text: $nav.search, placement: .sidebar, prompt: "Search")
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 260)
        } detail: {
            Group {
                switch current.id {
                case "looks": LooksPane()
                case "plugins": PluginsPane()
                case "agents": AgentsPane()
                case "assistant": ModelsPane()
                case "blocking": BlockingPane()
                case "sites": SitesPane()
                case "casting": CastPane()
                case "mail": MailPane()
                case "privacy": PrivacyPane()
                case "passwords": PasswordsPane()
                default: GeneralPane()
                }
            }
            .navigationTitle(current.title)
        }
        .toggleStyle(GradientSwitch())
        .onChange(of: nav.search) { _, _ in
            if let first = shown.first, !shown.contains(where: { $0.id == nav.pane }) { nav.pane = first.id }
        }
    }
}

/// A switch filled with the accent gradient when on, as in the design. Same size and feel as the Mac's own.
struct GradientSwitch: ToggleStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        LabeledContent {
            GradientSwitchKnob(isOn: configuration.$isOn)
                .opacity(enabled ? 1 : 0.45)
        } label: {
            configuration.label
        }
    }
}

struct GradientSwitchKnob: View {
    @Binding var isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let stops = (RGB(NSColor.controlAccentColor) ?? RGB(r: 0, g: 0.48, b: 1)).gradientStops.map(\.color)
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? AnyShapeStyle(LinearGradient(colors: stops, startPoint: .topLeading, endPoint: .bottomTrailing)) : AnyShapeStyle(Color.primary.opacity(0.14)))
                .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(isOn ? 0.35 : 0.08), .clear], startPoint: .top, endPoint: .center), lineWidth: 1))
            Circle()
                .fill(.white)
                .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                .padding(2)
        }
        .frame(width: 38, height: 22)
        .contentShape(Capsule())
        .onTapGesture { withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { isOn.toggle() } }
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAction { isOn.toggle() }
    }
}

/// A small rounded square with an icon in it, for rows in Settings.
private struct IconTile: View {
    let symbol: String
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.55, weight: .medium))
            .frame(width: size, height: size)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
    }
}

private struct GeneralPane: View {
    private let app = AppModel.shared

    var body: some View {
        @Bindable var app = app
        Form {
            Picker("Search with", selection: $app.settings.searchTemplate) {
                ForEach(AppSettings.searchEngines, id: \.template) { Text($0.name).tag($0.template) }
            }
            Toggle(isOn: $app.settings.searchSuggestions) {
                Text("Show search suggestions while typing")
                Text("What you type in the address field is sent to your search engine, without cookies, to suggest searches.")
            }
            .disabled(SearchSuggestions.endpoint(for: app.settings.searchTemplate) == nil)
            Toggle(isOn: $app.settings.groupTabs) {
                Text("Group tabs from the same site")
                Text("Two or more tabs from one site sit together in the sidebar, and can be closed together.")
            }
            Toggle(isOn: $app.settings.handoff) {
                Text("Hand off pages to iPhone and iPad")
                Text("The page you are on shows on your other Apple devices, ready to open there. Handoff must be on in System Settings › General › AirDrop & Handoff.")
            }
            Picker("New tabs open", selection: $app.settings.newTabPage) {
                Text("Start page").tag("")
                Text("Google").tag("https://www.google.com")
                if !["https://www.google.com", ""].contains(app.settings.newTabPage) {
                    Text(app.settings.newTabPage).tag(app.settings.newTabPage)
                }
            }
            Toggle(isOn: $app.settings.rememberPageText) {
                Text("Search the words on pages in History")
                Text("Kept only on this Mac. Turn off to keep just titles and addresses.")
            }
            Toggle(isOn: $app.settings.spotlight) {
                Text("Show saved pages and Routines in Spotlight")
                Text("Find them from the Mac's own search. They stay on this Mac.")
            }
            Toggle(isOn: $app.settings.spotlightHistory) {
                Text("Show pages from History in Spotlight too")
            }
            .disabled(!app.settings.spotlight)
            Toggle(isOn: $app.settings.matchSite) {
                Text("Match the website’s colours")
                Text("With the Glass look, the whole window takes the colours of the site you are on.")
            }
            LabeledContent("Start up") {
                Text("Hold Shift while Kea starts to run with built-in plugins only.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            UpdatesSection()
            MadeAppsList()
        }
        .formStyle(.grouped)
        .onChange(of: app.settings.searchTemplate) { _, _ in app.save() }
        .onChange(of: app.settings.matchSite) { _, _ in app.save() }
        .onChange(of: app.settings.searchSuggestions) { _, _ in app.save() }
        .onChange(of: app.settings.groupTabs) { _, _ in app.save() }
        .onChange(of: app.settings.handoff) { _, _ in app.save(); app.browser.updateHandoff() }
        .onChange(of: app.settings.spotlight) { _, _ in app.save(); Task { await SpotlightIndex.shared.indexNow() } }
        .onChange(of: app.settings.spotlightHistory) { _, _ in app.save(); Task { await SpotlightIndex.shared.indexNow() } }
        .onChange(of: app.settings.newTabPage) { _, _ in app.save() }
    }
}

/// The version, "Install updates by themselves", and the check button with what it last found.
private struct UpdatesSection: View {
    private let app = AppModel.shared
    private var updater: Updater { .shared }

    var body: some View {
        @Bindable var app = app
        Section("Updates") {
            LabeledContent("Version") { Text(AppInfo.version).foregroundStyle(.secondary) }
            if updater.enabled {
                Toggle(isOn: $app.settings.autoUpdate) {
                    Text("Install updates by themselves")
                    Text("New versions download in the background and go in place when you quit Kea.")
                }
                .onChange(of: app.settings.autoUpdate) { _, on in
                    app.save()
                    if on, case .available(let info) = updater.phase { Task { await updater.download(info) } }
                }
                LabeledContent {
                    action
                } label: {
                    Text(title)
                    Text(detail)
                }
            } else {
                LabeledContent {
                    Text("Off in this copy").foregroundStyle(.secondary)
                } label: {
                    Text("Updates")
                    Text("This Kea was built on this Mac. Kea installed from its download page updates itself.")
                }
            }
        }
    }

    @ViewBuilder private var action: some View {
        switch updater.phase {
        case .ready:
            Button("Restart to Update") { updater.restartToUpdate() }
        case .available(let info):
            Button("Install and Restart") { Task { await updater.install(info, restart: true) } }
        case .checking, .downloading, .installing:
            ProgressView().controlSize(.small)
        default:
            Button("Check Now") { Task { await updater.check(manual: true) } }
        }
    }

    private var title: String {
        switch updater.phase {
        case .checking: "Checking…"
        case .available(let info): "Kea \(info.version) is out"
        case .downloading(let info, let share): "Downloading Kea \(info.version)… \(Int(share * 100))%"
        case .ready(let info, _): "Kea \(info.version) is ready"
        case .installing: "Updating…"
        default: "Check for updates"
        }
    }

    private var detail: String {
        switch updater.phase {
        case .failed(let reason): return "Last check failed: \(reason)"
        case .ready: return app.settings.autoUpdate ? "It goes in place when you quit, or now if you restart." : "Restart Kea to use it."
        default:
            guard let last = updater.lastChecked else { return "Not checked yet." }
            let time = last.formatted(date: .omitted, time: .shortened)
            if Calendar.current.isDateInToday(last) { return "Last checked today at \(time)." }
            if Calendar.current.isDateInYesterday(last) { return "Last checked yesterday at \(time)." }
            return "Last checked \(last.formatted(date: .abbreviated, time: .shortened))."
        }
    }
}

private struct PluginsPane: View {
    private let app = AppModel.shared
    @State private var confirmBack: PluginStore.Change?

    var body: some View {
        let records = app.host.records
        Form {
            Section {
                Toggle("Show the plugin rail", isOn: Binding(get: { app.settings.pluginRail }, set: { app.settings.pluginRail = $0; app.save() }))
            } footer: {
                Text("One icon for each plugin you added, down the right edge of the window. Click an icon to open the plugin. ⌃⌘E shows or hides the rail.")
            }
            Section {
                ForEach(records.filter { $0.manifest.kind == "feature" }) { record in PluginRow(record: record) }
            } header: {
                Text("Features")
            } footer: {
                Text("No plugin can ever: \(ManifestCheck.neverAllowed.joined(separator: ". ").lowercased()).")
            }

            Section("History") {
                if app.store.history.isEmpty {
                    Text("Changes to plugins and looks show here. You can go back to any of them.").foregroundStyle(.secondary)
                }
                ForEach(app.store.history.reversed().prefix(12)) { change in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(change.title)
                            Text("\(change.by) · \(change.date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if change.id != app.store.history.last?.id { Button("Go Back") { confirmBack = change } }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Go back to “\(confirmBack?.title ?? "")”?", isPresented: Binding(get: { confirmBack != nil }, set: { if !$0 { confirmBack = nil } })) {
            Button("Go Back") { if let change = confirmBack { app.store.goBack(to: change.id) }; confirmBack = nil }
            Button("Cancel", role: .cancel) { confirmBack = nil }
        } message: {
            Text("Plugins, switches and the look return to how they were then. This is added to the history, so you can undo it.")
        }
    }
}

private struct LooksPane: View {
    private let app = AppModel.shared

    var body: some View {
        ScrollView {
            LooksContent(compact: true)
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct PluginRow: View {
    let record: PluginRecord
    private let app = AppModel.shared

    var body: some View {
        let manifest = record.manifest
        let reads = manifest.permissions.compactMap { PluginPermission(rawValue: $0)?.plainWords }
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(manifest.name)
                if !manifest.summary.isEmpty { Text(manifest.summary).font(.caption).foregroundStyle(.secondary) }
                if record.origin != .builtin {
                    Text("\(record.origin.plainWords). Can use: \(reads.isEmpty ? "nothing outside itself" : reads.joined(separator: "; ")).")
                        .font(.caption).foregroundStyle(.secondary)
                    if !manifest.hosts.isEmpty {
                        Text("Sends to: \(manifest.hosts.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let error = record.error {
                    Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
                }
                if manifest.permissions.contains(PluginPermission.pageScript.rawValue) {
                    Toggle("Let it run inside pages", isOn: Binding(get: { app.pageAccess(manifest) == true },
                                                                    set: { app.setPageAccess(manifest, allow: $0) }))
                        .toggleStyle(.checkbox).font(.caption)
                }
            }
            Spacer()
            if record.origin != .builtin {
                Button("Remove") { app.removePlugin(record.id) }.controlSize(.small)
            }
            if Builtins.needed.contains(record.id) {
                Text("Always on").font(.caption).foregroundStyle(.secondary)
            } else {
                GradientSwitchKnob(isOn: Binding(get: { record.enabled }, set: { app.setPlugin(record.id, on: $0) }))
            }
        }
    }
}

private struct AgentsPane: View {
    private let app = AppModel.shared
    @State private var copied = false

    private var cli: String { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/kea").path }
    private var command: String {
        let path = cli.contains(" ") ? "\"\(cli)\"" : cli
        return "\(path) connect claude-code"
    }

    var body: some View {
        @Bindable var app = app
        Form {
            Section {
                Toggle(isOn: $app.settings.mcpEnabled) {
                    HStack(spacing: 12) {
                        IconTile(symbol: "point.3.filled.connected.trianglepath.dotted", size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Let agents use Kea").fontWeight(.medium)
                            Text("Coding agents and apps on this Mac can open tabs, read pages and click, through Kea’s MCP server. Kea listens on a file only your Mac account can open, never on the network.")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Toggle("Ask before a new agent connects", isOn: $app.settings.askBeforeAgentConnects)
                    .disabled(!app.settings.mcpEnabled)
                // Agents you chose Always Allow for. Take one off and Kea asks again next time.
                ForEach(app.settings.alwaysAllowedAgents, id: \.self) { name in
                    HStack(spacing: 12) {
                        IconTile(symbol: "checkmark.shield.fill")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(name)
                            Text("Always allowed to connect. Risky steps still ask.").font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Ask Again") {
                            app.settings.alwaysAllowedAgents.removeAll { $0 == name }
                            app.save()
                        }
                    }
                }
            }

            Section {
                Picker(selection: $app.settings.agentsOwnDesk) {
                    Text("The desk on screen").tag(false)
                    Text("The Agents desk").tag(true)
                } label: {
                    Text("New agents work in")
                    Text("The Agents desk keeps their tabs out of yours and uses your first desk’s logins.")
                }
                ForEach(app.settings.knownAgents, id: \.self) { name in
                    HStack(spacing: 12) {
                        IconTile(symbol: "terminal.fill")
                        Picker(name, selection: deskBinding(for: name)) {
                            Text("The desk on screen").tag("current")
                            Text("The Agents desk").tag("own")
                            Divider()
                            ForEach(app.desks.filter { !$0.forAgents }) { desk in
                                Text("Only the \(desk.name) desk").tag(desk.id)
                            }
                        }
                        Button {
                            app.settings.knownAgents.removeAll { $0 == name }
                            app.settings.agentDesks[name] = nil
                            app.save()
                        } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                        .buttonStyle(.plain)
                        .help("Forget \(name)")
                        .accessibilityLabel("Forget \(name)")
                    }
                }
            } header: {
                Text("Where agents work")
            } footer: {
                Text("An agent sees and uses only the tabs of its desk. You can watch it or take over any time.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .disabled(!app.settings.mcpEnabled)

            Section("Connect an agent") {
                HStack(alignment: .bottom, spacing: 12) {
                    Image(systemName: "terminal.fill").foregroundStyle(.secondary).padding(.bottom, 7)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Run this in Terminal to add Kea to Claude Code")
                        Text(command)
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(1).truncationMode(.head)
                            .textSelection(.enabled)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                    }
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc.fill").frame(minWidth: 64)
                    }
                    .controlSize(.large)
                }
                Text("Codex, Cursor and others: add an MCP server that runs \(cli) mcp")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }

            Section("Connected") {
                if !app.mcp.isRunning {
                    Text("Agents can’t connect while this is off.").foregroundStyle(.secondary)
                } else if app.mcp.clients.isEmpty {
                    Text("No outside agent is connected.").foregroundStyle(.secondary)
                }
                ForEach(app.mcp.clients) { client in
                    HStack(spacing: 12) {
                        IconTile(symbol: "terminal.fill")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(client.name)
                            Text("Connected \(client.connectedAt.formatted(.relative(presentation: .named))) · \(client.calls) steps" + (client.lastTool.map { ", last: \($0)" } ?? ""))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Disconnect") { app.mcp.disconnect(client.id) }
                    }
                }
                Button { SettingsNav.shared.pane = "assistant" } label: {
                    HStack(spacing: 12) {
                        IconTile(symbol: "sparkle")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Assistant")
                            Text(app.hasAPIKey ? "Built in · uses your Claude account" : "Built in · add a Claude key to use it")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Section("Always, for every agent") {
                HStack(alignment: .top, spacing: 16) {
                    rule("hand.raised.fill", "Hands checks to you", "Agents never answer “are you human” tests.")
                    rule("lock.fill", "Can’t see passwords", "Password fields stay blank to agents.")
                    rule("person.fill.checkmark", "Asks before risky steps", "Paying, posting, deleting: you press Allow.")
                }
                .padding(.vertical, 4)
            }
        }
        .formStyle(.grouped)
        .onChange(of: app.settings.mcpEnabled) { _, _ in app.applyMCPSetting(); app.save() }
        .onChange(of: app.settings.askBeforeAgentConnects) { _, _ in app.save() }
        .onChange(of: app.settings.agentsOwnDesk) { _, _ in app.save() }
    }

    private func deskBinding(for name: String) -> Binding<String> {
        Binding(get: { app.deskChoice(forAgent: name) },
                set: { app.settings.agentDesks[name] = $0; app.save() })
    }

    private func rule(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.primary.opacity(0.85)).frame(width: 18).padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ModelsPane: View {
    private let app = AppModel.shared
    @State private var key = ""
    @State private var saved = false

    static let models: [(id: String, name: String)] = [
        ("claude-opus-5-5", "Claude Opus 5.5"),
        ("claude-sonnet-5-5", "Claude Sonnet 5.5"),
        ("claude-haiku-5-5", "Claude Haiku 5.5"),
        ("claude-fable-5-2", "Claude Fable 5.2"),
    ]

    var body: some View {
        @Bindable var app = app
        Form {
            Section {
                SecureField("Claude API key", text: $key, prompt: Text(app.hasAPIKey ? "A key is saved" : "sk-ant-…"))
                HStack {
                    Button("Save Key") {
                        saved = Keychain.write("anthropic-api-key", key.trimmingCharacters(in: .whitespacesAndNewlines))
                        key = ""
                        app.refreshAPIKeyState()
                    }
                    .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                    if app.hasAPIKey {
                        Button("Remove Key") {
                            Keychain.write("anthropic-api-key", "")
                            saved = false
                            app.refreshAPIKeyState()
                        }
                    }
                    if saved { Text("Saved in your Keychain").font(.caption).foregroundStyle(.secondary) }
                }
            } footer: {
                Text("Make a key at platform.claude.com. It stays in your Mac's Keychain. What you ask the Assistant, and the pages it reads for you, are sent to Claude with this key, and usage is billed to that account.")
            }

            Section {
                Picker("Answer with", selection: $app.settings.answerWith) {
                    Text("Automatic").tag("auto")
                    Text("Claude").tag("claude")
                    Text("This Mac only").tag("mac")
                }
                LabeledContent("Apple's model on this Mac") {
                    switch app.onDevice.status {
                    case .ready: Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .off(let why): Text(why).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }
            } header: {
                Text("Who answers")
            } footer: {
                Text("Automatic: questions about a page are answered on this Mac by Apple's model, free and private. Jobs to do on pages, and pictures, go to Claude. Without a Claude key, every question stays on this Mac.")
            }
            .onAppear { app.onDevice.refresh() }

            Section {
                Picker("Model", selection: $app.settings.model) {
                    ForEach(ModelsPane.models, id: \.id) { Text($0.name).tag($0.id) }
                }
                Picker("Effort", selection: $app.settings.effort) {
                    Text("Low").tag("low")
                    Text("Medium").tag("medium")
                    Text("High").tag("high")
                    Text("Extra high").tag("xhigh")
                }
            } footer: {
                Text("More effort thinks longer and costs more. If the chosen model declines a request, Claude may answer with another of its models instead.")
            }
        }
        .formStyle(.grouped)
        .onChange(of: app.settings.model) { _, _ in app.save() }
        .onChange(of: app.settings.effort) { _, _ in app.save() }
        .onChange(of: app.settings.answerWith) { _, _ in app.save() }
    }
}

private struct BlockingPane: View {
    private let app = AppModel.shared

    var body: some View {
        let blocker = app.adBlocker
        let on = app.host.record("kea.ad-blocker")?.enabled ?? false
        Form {
            Section {
                Toggle("Block ads and trackers", isOn: Binding(get: { on }, set: { app.setPlugin("kea.ad-blocker", on: $0) }))
            } footer: {
                Text("Blocking runs inside WebKit, on your Mac. Kea itself shows no ads and has no tracking.")
            }

            Section {
                ForEach(blocker.lists, id: \.name) { list in
                    LabeledContent(list.name) {
                        Text("\(list.rules.formatted()) rules" + (list.updated.map { " · \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""))
                            .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button(blocker.isUpdating ? "Updating…" : "Update Lists Now") { Task { await blocker.update() } }
                        .disabled(blocker.isUpdating || !on)
                    if let error = blocker.lastError { Text(error).font(.caption).foregroundStyle(.secondary) }
                }
            } header: {
                Text("Lists")
            } footer: {
                Text("EasyList and EasyPrivacy are made by the EasyList authors (easylist.to) and are fetched from them once a week.")
            }

            Section("Sites where blocking is off") {
                if app.settings.adBlockOffSites.isEmpty {
                    Text("None. Use the shield in the toolbar to turn blocking off for a site.").foregroundStyle(.secondary)
                }
                ForEach(app.settings.adBlockOffSites, id: \.self) { site in
                    HStack {
                        Text(site)
                        Spacer()
                        Button("Block Again") { blocker.setOff(false, forHost: site) }.controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
