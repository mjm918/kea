import KeaCore
import SwiftUI

/// Settings › AI: the providers, a model for each job, and how the Assistant answers.
struct AIPane: View {
    private let app = AppModel.shared
    private let hub = AIHub.shared
    /// The provider whose set-up shows under its row.
    @State private var open: AIKind?

    var body: some View {
        @Bindable var app = app
        Form {
            Section {
                appleRow
                AIProviderRow(kind: .claude, open: $open)
                ForEach(AIKind.added, id: \.self) { AIProviderRow(kind: $0, open: $open) }
            } header: {
                Text("Providers")
            } footer: {
                Text("Keys go in your Mac’s Keychain. What a model outside this Mac is given to read is sent to that provider, and its use is billed to your account there.")
            }

            Section {
                ForEach(AIJob.allCases, id: \.self) { AIJobRow(job: $0) }
                Picker(selection: Binding(get: { hub.assistantPick }, set: { hub.assistantPick = $0 })) {
                    if app.hasAPIKey || hub.assistantProvider == nil {
                        ForEach(assistantModels) { Text($0.name).tag(AIKind.claude.rawValue + "|" + $0.id) }
                    }
                    let others = hub.assistantOthers
                    if !others.isEmpty {
                        Divider()
                        ForEach(others, id: \.id) { one in
                            Text(one.small + "  ·  " + (one.onThisMac ? "on this Mac" : one.kind.title)).tag(one.id + "|" + one.small)
                        }
                    }
                } label: {
                    Text("Assistant in pages")
                    Text(hub.assistantProvider == nil
                         ? "Clicks, types, reads the screen. It works best on Claude."
                         : "Clicks, types, reads the screen. This model must know how to use tools. Pictures of the page are left out if it cannot see.")
                }
                // With no Claude key, another provider that is ready can still be picked here.
                .disabled(!app.hasAPIKey && hub.assistantOthers.isEmpty)
                LabeledContent {
                    Text("Same as the Assistant").foregroundStyle(.secondary)
                } label: {
                    Text("Agents inside plugins")
                    Text("A plugin that asks a model gets the Assistant’s.")
                }
            } header: {
                Text("A model for each job")
            } footer: {
                Text("Automatic keeps mail on this Mac: Apple’s model sorts, sums up and writes. Only a long thread or a wide question goes to a bigger model, and only for the accounts where you allowed that in Settings › Mail. Without Apple’s model, a model on this Mac comes first, then your provider’s.")
            }

            Section {
                Picker("Answer with", selection: $app.settings.answerWith) {
                    Text("Automatic").tag("auto")
                    Text(hub.assistantName).tag("claude")
                    Text("This Mac only").tag("mac")
                }
                Picker("Effort", selection: $app.settings.effort) {
                    Text("Low").tag("low")
                    Text("Medium").tag("medium")
                    Text("High").tag("high")
                    Text("Extra high").tag("xhigh")
                }
                .disabled(hub.assistantProvider != nil)
            } header: {
                Text("The Assistant")
            } footer: {
                Text(hub.assistantProvider == nil
                     ? "Automatic: questions about a page are answered on this Mac by Apple’s model, free and private. Jobs to do on pages, and pictures, go to Claude. More effort thinks longer and costs more. If the chosen model declines a request, Claude may answer with another of its models instead."
                     : (hub.assistantProvider?.onThisMac == true
                        ? "Automatic: questions about a page are answered on this Mac by Apple’s model. Jobs to do on pages, and pictures, go to the model picked above, which also runs on this Mac: nothing the Assistant reads leaves it. Effort is a setting of Claude’s only."
                        : "Automatic: questions about a page are answered on this Mac by Apple’s model, free and private. Jobs to do on pages, and pictures, go to the model picked above: what the Assistant reads on a page is sent to that provider. Effort is a setting of Claude’s only."))
            }
        }
        .formStyle(.grouped)
        .onAppear {
            app.onDevice.refresh()
            #if DEBUG
            if let shown = DebugState.aiOpen { open = shown }
            #endif
        }
        .task { await hub.refreshClaudeModels() }
        .onChange(of: app.settings.model) { _, _ in app.save() }
        .onChange(of: app.settings.effort) { _, _ in app.save() }
        .onChange(of: app.settings.answerWith) { _, _ in app.save() }
    }

    /// Claude's models, and the one in use even when Claude no longer lists it.
    private var assistantModels: [AIModel] {
        var list = hub.claudeModels
        if !list.contains(where: { $0.id == app.settings.model }) { list.append(AIModel(id: app.settings.model)) }
        return list
    }

    private var appleRow: some View {
        LabeledContent {
            switch app.onDevice.status {
            case .ready: AIStatus(text: "Ready", good: true)
            case .off(let why): Text(why).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
        } label: {
            Label {
                Text(AIKind.apple.title)
                Text(AIKind.apple.note)
            } icon: {
                Image(systemName: "apple.logo")
            }
        }
    }
}

private struct AIStatus: View {
    var text: String
    var good: Bool

    var body: some View {
        Label(text, systemImage: good ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            .foregroundStyle(good ? Color.green : Color.secondary)
    }
}

/// One provider: its state, and its set-up underneath while it is open.
private struct AIProviderRow: View {
    let kind: AIKind
    @Binding var open: AIKind?
    private let app = AppModel.shared
    private let hub = AIHub.shared
    @State private var key = ""
    @State private var address = ""
    @State private var tested: String?

    private var saved: AISavedProvider? { hub.provider(kind) }
    private var connected: Bool { kind == .claude ? app.hasAPIKey : saved != nil }
    private var isOpen: Bool { open == kind }

    private var symbol: String {
        switch kind {
        case .claude: "sparkle"
        case .local: "desktopcomputer"
        case .custom: "server.rack"
        default: "cloud.fill"
        }
    }

    private var note: String {
        if kind == .claude { return app.hasAPIKey ? "Your key is saved." : kind.note }
        guard let saved else { return kind.note }
        if saved.model.isEmpty { return "Pick a model to finish." }
        let name = saved.models.first { $0.id == saved.model }?.name ?? saved.model
        return kind.asksAddress ? "\(name) · \(shortAddress(saved.address))" : name
    }

    private func shortAddress(_ text: String) -> String {
        URLComponents(string: text).flatMap { parts in parts.host.map { $0 + (parts.port.map { ":\($0)" } ?? "") } } ?? text
    }

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                if hub.busy.contains(kind) { ProgressView().controlSize(.small) }
                if connected, saved?.model.isEmpty != true || kind == .claude { AIStatus(text: kind == .claude ? "Connected" : "Ready", good: true) }
                Button(isOpen ? "Done" : (connected ? "Change" : (kind.needsKey ? "Add Key" : "Set Up"))) { toggle() }
            }
        } label: {
            Label {
                Text(kind.title)
                Text(note)
            } icon: {
                Image(systemName: symbol)
            }
        }
        .task(id: isOpen) {
            // However the set-up was opened, it starts from what is saved.
            if isOpen, address.isEmpty { address = saved?.address ?? "" }
        }
        if isOpen { editor }
    }

    private func toggle() {
        if isOpen {
            open = nil
            return
        }
        key = ""
        tested = nil
        address = saved?.address ?? ""
        open = kind
        // A local model is looked for at once: most people never have to type its address.
        if kind == .local, saved == nil { Task { if await hub.findLocal() { address = hub.provider(.local)?.address ?? "" } } }
    }

    @ViewBuilder private var editor: some View {
        if kind.asksAddress {
            TextField("Address", text: $address, prompt: Text(kind == .local ? "http://localhost:11434/v1" : "https://ai.yourcompany.com/v1"))
                .autocorrectionDisabled()
                .onSubmit { connect() }
        }
        if kind != .local {
            SecureField(kind == .custom ? "API key, if it needs one" : "API key", text: $key, prompt: Text(hasKey ? "A key is saved" : (kind == .claude ? "sk-ant-…" : "Paste the key")))
                .onSubmit { connect() }
        }
        if let saved, !saved.models.isEmpty, kind != .claude {
            LabeledContent {
                AIModelMenu(models: saved.models, picked: saved.model) { hub.setModel($0, for: kind); tested = nil }
            } label: {
                Text("Model")
                Text(saved.models.count == 1 ? "This server has one model." : "\(saved.models.count) models. Pick the one Kea uses from this provider.")
            }
        }
        if let problem = hub.problems[kind] {
            Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary).font(.callout)
        } else if let tested {
            Label(tested, systemImage: "checkmark.circle.fill").foregroundStyle(.secondary).font(.callout)
        }
        HStack {
            if kind == .local {
                Button("Look on This Mac") { Task { if await hub.findLocal() { address = hub.provider(.local)?.address ?? "" } } }
            }
            Button(connectTitle) { connect() }.disabled(!canConnect || hub.busy.contains(kind))
            if kind != .claude, saved?.model.isEmpty == false {
                Button("Try It") {
                    Task { tested = await hub.test(kind) == nil ? "The model answered." : nil }
                }
                .disabled(hub.busy.contains(kind))
            }
            Spacer()
            if connected {
                Button(kind.needsKey ? "Remove Key" : "Remove", role: .destructive) { remove() }
            }
        }
    }

    private var hasKey: Bool { kind == .claude ? app.hasAPIKey : hub.keyed.contains(kind) }

    private var connectTitle: String {
        if kind == .claude { return "Save Key" }
        return connected ? "Ask Again" : "Connect"
    }

    private var canConnect: Bool {
        let typed = !key.trimmingCharacters(in: .whitespaces).isEmpty
        switch kind {
        case .claude: return typed
        case .local: return !address.trimmingCharacters(in: .whitespaces).isEmpty
        case .custom: return !address.trimmingCharacters(in: .whitespaces).isEmpty
        default: return typed || hasKey
        }
    }

    private func connect() {
        guard canConnect else { return }
        let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .claude {
            Keychain.write("anthropic-api-key", typed)
            key = ""
            app.refreshAPIKeyState()
            tested = "Saved in your Keychain."
            Task { await hub.refreshClaudeModels() }
            return
        }
        tested = nil
        let where_ = address
        // A custom server that needs no key: an empty key is saved as "no key". Others keep the saved key when none was typed.
        let sent: String? = typed.isEmpty ? (kind == .custom && !hasKey ? "" : nil) : typed
        Task {
            if await hub.connect(kind, key: sent, address: where_) {
                key = ""
                address = hub.provider(kind)?.address ?? where_
                tested = "Connected."
            }
        }
    }

    private func remove() {
        if kind == .claude {
            Keychain.write("anthropic-api-key", "")
            app.refreshAPIKeyState()
        } else {
            hub.remove(kind)
        }
        key = ""
        tested = nil
        open = nil
    }
}

/// A provider's models, in a list you can search. Some providers have hundreds.
private struct AIModelMenu: View {
    var models: [AIModel]
    var picked: String
    var pick: (String) -> Void
    @State private var showing = false
    @State private var search = ""

    private var shown: [AIModel] {
        let words = search.lowercased().split(separator: " ")
        guard !words.isEmpty else { return models }
        return models.filter { model in words.allSatisfy { model.id.lowercased().contains($0) || model.name.lowercased().contains($0) } }
    }

    var body: some View {
        Button {
            search = ""
            showing = true
        } label: {
            HStack(spacing: 5) {
                Text(picked.isEmpty ? "Pick a Model" : (models.first { $0.id == picked }?.name ?? picked)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(spacing: 0) {
                if models.count > 8 {
                    TextField("Search", text: $search, prompt: Text("Search \(models.count) models"))
                        .textFieldStyle(.roundedBorder)
                        .padding(10)
                }
                List(shown) { model in
                    Button {
                        pick(model.id)
                        showing = false
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(model.name).lineLimit(1)
                                if model.name != model.id { Text(model.id).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            }
                            Spacer(minLength: 8)
                            if model.id == picked { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
            .frame(width: 340, height: min(420, CGFloat(max(shown.count, 3)) * 34 + (models.count > 8 ? 60 : 16)))
        }
    }
}

/// One job, and the menu of who does it.
private struct AIJobRow: View {
    let job: AIJob
    private let hub = AIHub.shared

    var body: some View {
        let offers = hub.offers(for: job)
        Picker(selection: Binding(get: { hub.choice(for: job).saved }, set: { hub.choose(AIChoice($0), for: job) })) {
            ForEach(offers) { offer in
                Text(offer.note.isEmpty ? offer.title : "\(offer.title)  ·  \(offer.note)").tag(offer.id)
            }
        } label: {
            Text(job.title)
            Text(job.note)
        }
    }
}
