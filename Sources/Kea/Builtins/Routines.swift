import AppKit
import KeaCore
import SwiftUI

/// Routines: a job you asked the Assistant to do once, saved to run again with one click, from ⌘K,
/// the sidebar, Shortcuts or a kea:// link.
@MainActor @Observable
final class RoutinesModel {
    private(set) var routines: [Routine] = []
    @ObservationIgnored private var store: RoutineStore?
    /// The routine being made or changed in the editor.
    var editing: Routine?
    var on = false

    func load(from file: URL) {
        store = RoutineStore(file: file)
        routines = store?.routines ?? []
        if store?.lost == true { SyncModel.lost(["routine"], in: AppModel.shared.supportDir) }
    }

    /// The last change reached the disk.
    var wrote: Bool { store?.wrote ?? false }

    func find(_ key: String) -> Routine? { store?.find(key) }

    @discardableResult
    func save(_ routine: Routine) -> Routine? {
        let saved = store?.save(routine)
        routines = store?.routines ?? []
        SpotlightIndex.shared.changed(after: 2)
        SyncModel.shared.nudge()
        return saved
    }

    func remove(_ routine: Routine) {
        store?.remove(routine.id)
        routines = store?.routines ?? []
        SpotlightIndex.shared.changed(after: 2)
        SyncModel.shared.nudge()
    }

    /// Opens the editor with what the user asked the Assistant in this chat.
    func newFromChat() {
        let asked = AppModel.shared.assistant.run.entries.compactMap { entry -> String? in
            if case .user(_, let text) = entry { return text } else { return nil }
        }
        let prompt = asked.joined(separator: "\n\nThen: ")
        let url = AppModel.shared.browser.tab?.url?.absoluteString
        editing = Routine(name: Routine.suggestedName(for: asked.first ?? ""), prompt: prompt, startURL: url)
    }

    func newBlank() {
        editing = Routine(name: "", prompt: "", startURL: AppModel.shared.browser.tab?.url?.absoluteString)
    }

    /// Runs one: opens its page, then hands its words to the Assistant in a new chat.
    /// From a link or Shortcut, it asks first unless the user said it may run without asking.
    func run(_ routine: Routine, fromLink: Bool = false) {
        let app = AppModel.shared
        Task { @MainActor in
            guard app.assistantReady else {
                app.toast("Routines use the Assistant. Set up a model for it in Settings › AI.")
                (NSApp.delegate as? AppDelegate)?.showSettings(pane: "assistant")
                return
            }
            if fromLink, !routine.runsFromLinks {
                let ok = await app.agents.ask(who: "A link or a shortcut", title: "Run the routine “\(routine.name)”",
                                              reason: "The Assistant will: \(routine.prompt.prefix(300))", allowLabel: "Run")
                guard ok else { return }
            }
            if let text = routine.startURL, let url = URL(string: text) {
                let tab = app.browser.newTab(url: url)
                // Give the page a moment, so the Assistant reads it and not a blank tab.
                for _ in 0..<30 where tab.isLoading || tab.url == nil { try? await Task.sleep(for: .milliseconds(200)) }
            }
            app.assistant.newChat()
            app.browser.showPanel(Builtins.assistantPanel)
            app.assistant.send("Routine “\(routine.name)”: \(routine.prompt)")
            store?.markRun(routine.id)
            routines = store?.routines ?? []
        }
    }
}

final class RoutinesPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        let app = AppModel.shared
        if let folder = app.host.dataDirectory?.appendingPathComponent("kea.routines", isDirectory: true) {
            app.routines.load(from: folder.appendingPathComponent("routines.json"))
        }
        app.routines.on = true
        ctx.add(.sidebarSection, "section", order: 40, .panel(.init(title: "Routines", symbol: "clock", content: .native("routines"))))
        ctx.add(.command, "new", order: 60, .command(.init(title: "New Routine…", subtitle: "A job for the Assistant you can run again", symbol: "repeat") {
            app.routines.newBlank()
        }))
        ctx.add(.command, "save-chat", order: 61, .command(.init(title: "Save This Chat as a Routine", symbol: "repeat") {
            app.routines.newFromChat()
        }))
        ctx.add(.agentTool, "routine_list", order: 0, .tool(Self.listTool))
        ctx.onUnload { app.routines.on = false; app.routines.editing = nil }
    }

    /// Outside agents can see the user's routines and follow one's steps themselves.
    static let listTool = ToolSpec(
        name: "routine_list",
        description: "Lists the user's saved Routines in Kea: jobs they asked for once and saved to run again. Each has a name, the page it starts on and what to do. When the user asks you to run one, open its page and do what it says.",
        inputSchema: ToolSpec.schema([:])
    ) { _, _ in
        let routines = AppModel.shared.routines.routines
        guard !routines.isEmpty else { return ToolOutput("The user has no Routines yet.") }
        return ToolOutput(routines.map { r in
            var text = "\(r.name)\n  Do: \(r.prompt)"
            if let url = r.startURL { text += "\n  Starts on: \(url)" }
            return text
        }.joined(separator: "\n"))
    }
}

/// The Routines section in the sidebar: each one with a play button.
struct RoutinesSection: View {
    private let app = AppModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if app.routines.routines.isEmpty {
                Text("Ask the Assistant to do a job, then save it here to run again in one click.")
                    .font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.5))
                    .padding(.horizontal, 9)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(app.routines.routines) { routine in RoutineRow(routine: routine) }
        }
    }
}

private struct RoutineRow: View {
    let routine: Routine
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button { app.routines.run(routine) } label: {
            HStack(spacing: 9) {
                Image(systemName: hovering ? "play.fill" : "repeat")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .foregroundStyle(theme.ink.opacity(hovering ? 0.9 : 0.6))
                    .contentTransition(.symbolEffect(.replace))
                Text(routine.name).font(theme.font()).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: 4)
                if hovering, routine.runs > 0 {
                    Text("\(routine.runs)×").font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.5)).monospacedDigit()
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(theme.ink.opacity(hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Run: \(routine.prompt.prefix(140))")
        .contextMenu {
            Button("Run") { app.routines.run(routine) }
            Button("Edit…") { app.routines.editing = routine }
            Button("Copy Link for Shortcuts") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(routine.link, forType: .string)
                app.toast("Copied. In Shortcuts, use Open URLs with this link.")
            }
            Divider()
            Button("Delete") { app.routines.remove(routine) }
        }
    }
}

/// Make or change a routine: its name, what to do, where it starts, and whether links may run it.
struct RoutineSheet: View {
    @State var routine: Routine
    private let app = AppModel.shared
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let isNew = app.routines.find(routine.id) == nil
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Text(isNew ? "New Routine" : "Edit Routine").font(.system(size: 20, weight: .semibold))
                Text("The Assistant does this each time you run it. Risky steps still wait for your OK.").foregroundStyle(.secondary)
            }
            field("Name") {
                TextField("Morning news", text: $routine.name).textFieldStyle(.roundedBorder).focused($focused)
            }
            field("What to do") {
                TextEditor(text: $routine.prompt)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 110)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            }
            field("Starts on") {
                TextField("The page that is open", text: Binding(get: { routine.startURL ?? "" },
                                                                 set: { routine.startURL = $0.isEmpty ? nil : $0 }))
                    .textFieldStyle(.roundedBorder)
            }
            Toggle(isOn: $routine.runsFromLinks) {
                Text("Shortcuts and links can run it without asking")
                Text(routine.link).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack {
                if !isNew {
                    Button("Delete", role: .destructive) { app.routines.remove(routine); app.routines.editing = nil }
                        .buttonStyle(BarButtonStyle())
                }
                Spacer()
                Button("Cancel") { app.routines.editing = nil }
                    .buttonStyle(BarButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Save Routine" : "Save") {
                    if let saved = app.routines.save(routine) { app.toast("Saved “\(saved.name)”. Run it from the sidebar or ⌘K.") }
                    app.routines.editing = nil
                }
                .buttonStyle(BarButtonStyle(main: true))
                .keyboardShortcut(.defaultAction)
                .disabled(routine.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
        .glassBehind(.regular.tint((scheme == .dark ? Color.black : Color.white).opacity(0.35)), in: shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 40, y: 20)
        .onAppear { focused = routine.name.isEmpty }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.callout.weight(.medium)).foregroundStyle(.secondary)
            content()
        }
    }
}

extension AppModel {
    /// Handles kea:// links from Shortcuts, Focus automations and other apps.
    func handle(_ link: KeaLink) {
        switch link {
        case .routine(let key):
            guard routines.on, let routine = routines.find(key) else { toast("No routine called “\(key)”."); return }
            routines.run(routine, fromLink: true)
        case .desk(let name):
            guard let desk = desks.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { toast("No desk called “\(name)”."); return }
            browser.switchDesk(desk)
        case .open(let url):
            browser.newTab(url: url)
        case .search(let text):
            browser.open(text, inNewTab: true)
        case .history(let text):
            browser.historyQuery = text
            browser.historyOpen = true
        case .nest(let url):
            // From the page behind the link, in another browser. Only links to Nests are taken this way.
            if let link = nests.sharing.link(in: url) { nests.sharing.open(link) } else { toast("Kea can’t open that link.") }
        case .plugin(let page):
            guard host.registry.panels(.page).contains(where: { $0.0.id == page }) else { toast("That plugin page is not here."); return }
            openPluginPage(page)
        }
    }
}
