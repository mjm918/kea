import AppKit
import KeaCore
import Observation
import SwiftUI

/// Post Once: write one post, Kea shapes it for each site, then opens each site's post box with the
/// words filled in. You read it there and press Post yourself.
final class PostOncePlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        let app = AppModel.shared
        let open = {
            Task { @MainActor in
                let model = PostOnceModel.shared
                if model.draft.isEmpty, let tab = app.browser.tab, !tab.isStartPage {
                    let picked = await tab.webView.run("return String(window.getSelection() || '').trim()").stringValue ?? ""
                    if !picked.isEmpty { model.draft = picked + "\n\n" + (tab.url?.absoluteString ?? "") }
                }
                app.browser.postOnceOpen = true
            }
        }
        ctx.add(.command, "open", order: 60, .command(.init(title: "Post Once…", subtitle: "One post, shaped for each site. You press Post.", symbol: "paperplane", shortcut: "ctrl+cmd+p") { _ = open() }))
        ctx.add(.contextMenuItem, "menu", order: 60, .command(.init(title: "Post Once…", symbol: "paperplane") { _ = open() }))
        ctx.add(.agentTool, "draft", order: 60, .tool(ToolSpec(
            name: "post_once",
            description: "Opens Post Once with a draft post. Kea shapes it for X, Bluesky, Threads, LinkedIn and Mastodon and the user checks each one and presses Post on each site. You never post.",
            inputSchema: ToolSpec.schema(["text": ["type": "string", "description": "The post, in the user's words"]], required: ["text"])
        ) { input, _ in
            guard let text = input["text"]?.stringValue, !text.isEmpty else { return .error("text is missing") }
            let model = PostOnceModel.shared
            model.draft = text
            app.browser.postOnceOpen = true
            model.shape()
            return ToolOutput("Post Once is open with the draft. The user checks each version and presses Post on each site.")
        }))
        ctx.onUnload { app.browser.postOnceOpen = false }
    }
}

@MainActor @Observable final class PostOnceModel {
    static let shared = PostOnceModel()

    var draft = ""
    var chosen: Set<String> = ["x", "bluesky", "threads", "linkedin"]
    var versions: [String: String] = [:]
    var shaping = false
    var shapedBy = ""
    var problem: String?
    @ObservationIgnored private var job: Task<Void, Never>?

    private var app: AppModel { AppModel.shared }
    var sites: [PostOnce.Site] { PostOnce.sites.filter { chosen.contains($0.id) } }

    func toggle(_ id: String) {
        if chosen.contains(id) { chosen.remove(id) } else { chosen.insert(id) }
    }

    func text(for site: PostOnce.Site) -> String { versions[site.id] ?? PostOnce.fit(draft, to: site) }

    /// Claude when there is a key, else Apple's model on this Mac, else a plain cut to fit.
    func shape() {
        let post = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let sites = sites
        guard !post.isEmpty, !sites.isEmpty else { return }
        job?.cancel()
        shaping = true
        problem = nil
        job = Task { [weak self] in
            guard let self else { return }
            defer { self.shaping = false }
            var out: [String: String] = [:]
            let key = app.apiKey()
            do {
                if app.settings.answerWith != "mac", let other = AIHub.shared.assistantProvider {
                    // The Assistant runs on another provider: the post is shaped there too.
                    let client = OpenAIChatClient(base: other.base, key: AIHub.shared.key(other.kind), model: other.model)
                    let reply = try await client.send(system: PostOnce.instructions, tools: [],
                                                      messages: [["role": "user", "content": .string(PostOnce.prompt(post, sites: sites))]])
                    out = PostOnce.parse(reply.text, sites: sites)
                    shapedBy = other.onThisMac ? "Shaped on this Mac by your local model" : "Shaped by \(other.kind.title)"
                } else if !key.isEmpty, app.settings.answerWith != "mac" {
                    let client = ClaudeClient(config: ClaudeConfig(apiKey: key, model: app.settings.model, effort: "low"))
                    let reply = try await client.send(system: PostOnce.instructions, tools: [],
                                                      messages: [["role": "user", "content": .string(PostOnce.prompt(post, sites: sites))]])
                    out = PostOnce.parse(reply.text, sites: sites)
                    shapedBy = "Shaped by Claude"
                } else if app.onDevice.ready {
                    for site in sites {
                        var text = try await app.onDevice.rewrite(PostOnce.prompt(post, site: site), instructions: PostOnce.instructions)
                        // The small model often runs long: ask once more for a shorter one.
                        if PostOnce.count(text, for: site.id) > site.limit {
                            text = try await app.onDevice.rewrite(PostOnce.prompt(text, site: site) + "\n\nIt is too long now: make it shorter.", instructions: PostOnce.instructions)
                        }
                        out[site.id] = text
                        guard !Task.isCancelled else { return }
                        versions[site.id] = PostOnce.fit(out[site.id] ?? post, to: site)
                    }
                    shapedBy = "Shaped on this Mac by Apple's model"
                } else {
                    shapedBy = "Cut to fit. Add a Claude key, or turn on Apple Intelligence, to have it rewritten."
                }
            } catch {
                guard !Task.isCancelled else { return }
                problem = "Couldn't shape it: \(error.localizedDescription). Each site has the post cut to fit instead."
            }
            guard !Task.isCancelled else { return }
            for site in sites { versions[site.id] = PostOnce.fit(out[site.id] ?? post, to: site) }
        }
    }

    /// Opens the site's post box in a new tab, with the words filled in.
    func open(_ site: PostOnce.Site) {
        guard let url = PostOnce.composeURL(text(for: site), site: site.id, mastodonServer: app.settings.mastodonServer) else {
            app.toast("Add your Mastodon server first")
            return
        }
        app.browser.open(url.absoluteString, inNewTab: true)
    }

    func openAll() {
        let ready = sites.filter { PostOnce.composeURL("x", site: $0.id, mastodonServer: app.settings.mastodonServer) != nil }
        app.browser.postOnceOpen = false
        for site in ready { open(site) }
        app.toast("Opened \(ready.count) \(ready.count == 1 ? "site" : "sites"). Check each one and press Post.")
    }
}

struct PostOnceSheet: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @FocusState private var writing: Bool

    var body: some View {
        @Bindable var model = PostOnceModel.shared
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Post Once").font(.system(size: 18, weight: .semibold))
                    Text("Write it once. Kea shapes it for each site, then you press Post there.")
                        .font(.callout).foregroundStyle(theme.ink.opacity(0.6))
                }
                Spacer()
                Button("Done") { browser.postOnceOpen = false }
                    .buttonStyle(BarButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button {
                    model.openAll()
                } label: { Label("Open All to Post", systemImage: "arrow.up.forward.app") }
                    .buttonStyle(BarButtonStyle(main: true))
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.sites.isEmpty || model.shaping)
            }
            HStack(alignment: .top, spacing: 18) {
                compose(model)
                    .frame(width: 330)
                Divider().opacity(0.5)
                results(model)
            }
        }
        .foregroundStyle(theme.ink)
        .padding(22)
        .frame(maxWidth: 1040, maxHeight: 640)
        .glassBehind(.regular, in: shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
        .padding(40)
        .onAppear { writing = model.draft.isEmpty }
    }

    private func compose(_ model: PostOnceModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 12) {
            Text("Your post").font(.subheadline.weight(.semibold)).foregroundStyle(theme.ink.opacity(0.7))
            TextEditor(text: $model.draft)
                .font(theme.font(1))
                .scrollContentBackground(.hidden)
                .focused($writing)
                .padding(10)
                .frame(minHeight: 170, maxHeight: 230)
                .background(theme.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if model.draft.isEmpty {
                        Text("What do you want to say?").font(theme.font(1)).foregroundStyle(theme.ink.opacity(0.35))
                            .padding(.horizontal, 15).padding(.vertical, 10).allowsHitTesting(false)
                    }
                }
            HStack(spacing: 8) {
                if let tab = browser.tab, let url = tab.url, !tab.isStartPage, !model.draft.contains(url.absoluteString) {
                    Button {
                        model.draft += (model.draft.isEmpty || model.draft.hasSuffix("\n") ? "" : "\n\n") + url.absoluteString
                    } label: { Label("Add This Page's Link", systemImage: "link") }
                        .buttonStyle(BarButtonStyle())
                }
                Spacer()
                Button {
                    model.shape()
                } label: { Label(model.versions.isEmpty ? "Shape for Each Site" : "Shape Again", systemImage: "wand.and.stars") }
                    .buttonStyle(BarButtonStyle(main: model.versions.isEmpty))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.sites.isEmpty || model.shaping)
            }
            Text("Post to").font(.subheadline.weight(.semibold)).foregroundStyle(theme.ink.opacity(0.7)).padding(.top, 6)
            VStack(spacing: 2) {
                ForEach(PostOnce.sites) { site in
                    Toggle(isOn: Binding(get: { model.chosen.contains(site.id) }, set: { _ in model.toggle(site.id) })) {
                        HStack(spacing: 8) {
                            SiteMark(site: site)
                            Text(site.name)
                            Spacer()
                            Text(verbatim: "\(site.limit)").font(.caption.monospacedDigit()).foregroundStyle(theme.ink.opacity(0.45))
                        }
                    }
                    .toggleStyle(.checkbox)
                    .padding(.vertical, 3)
                }
            }
            if model.chosen.contains("mastodon") {
                TextField("Your Mastodon server, like mastodon.social", text: Binding(get: { app.settings.mastodonServer },
                                                                                       set: { app.settings.mastodonServer = $0; app.save() }))
                    .textFieldStyle(.roundedBorder)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func results(_ model: PostOnceModel) -> some View {
        if model.sites.isEmpty {
            placeholder("paperplane", "Pick where to post", "Tick one or more sites on the left.")
        } else if model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            placeholder("square.and.pencil", "Write your post", "Each site gets its own version here: the right length and tone. Nothing is posted until you press Post on the site.")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if model.shaping {
                        ProgressView().controlSize(.small)
                        Text("Shaping…").foregroundStyle(theme.ink.opacity(0.6))
                    } else if let problem = model.problem {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(problem).foregroundStyle(theme.ink.opacity(0.7))
                    } else if !model.shapedBy.isEmpty {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.accent)
                        Text(model.shapedBy).foregroundStyle(theme.ink.opacity(0.6))
                    } else {
                        Text("Press Shape for Each Site, or edit each one yourself.").foregroundStyle(theme.ink.opacity(0.6))
                    }
                }
                .font(.callout)
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(model.sites) { site in SiteVersion(site: site) }
                    }
                    .padding(.bottom, 6)
                }
                .scrollIndicators(.automatic)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func placeholder(_ symbol: String, _ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 30, weight: .light)).foregroundStyle(theme.ink.opacity(0.35))
            Text(title).font(.headline)
            Text(text).multilineTextAlignment(.center).foregroundStyle(theme.ink.opacity(0.6)).frame(maxWidth: 340)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A site's letter, in a small filled square.
private struct SiteMark: View {
    let site: PostOnce.Site
    @Environment(\.theme) private var theme
    var body: some View {
        Text(site.mark)
            .font(.system(size: site.mark.count > 1 ? 9 : 11, weight: .bold, design: .rounded))
            .foregroundStyle(theme.ink.opacity(0.85))
            .frame(width: 20, height: 20)
            .background(theme.ink.opacity(0.1), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// One site's version: editable, with its count and a button to open the site's post box.
private struct SiteVersion: View {
    let site: PostOnce.Site
    private let app = AppModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let model = PostOnceModel.shared
        let text = model.text(for: site)
        let used = PostOnce.count(text, for: site.id)
        let over = used > site.limit
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SiteMark(site: site)
                Text(site.name).font(.headline)
                Spacer()
                Text(verbatim: "\(used) / \(site.limit)")
                    .font(.caption.monospacedDigit().weight(over ? .semibold : .regular))
                    .foregroundStyle(over ? Color.red : theme.ink.opacity(0.5))
            }
            TextEditor(text: Binding(get: { model.text(for: site) }, set: { model.versions[site.id] = $0 }))
                .font(theme.font())
                .scrollContentBackground(.hidden)
                .frame(minHeight: site.limit > 1000 ? 120 : 70, maxHeight: 200)
                .fixedSize(horizontal: false, vertical: true)
                .opacity(model.shaping && model.versions[site.id] == nil ? 0.4 : 1)
            HStack(spacing: 8) {
                if over {
                    Text("Too long for \(site.name)").font(.caption).foregroundStyle(.red)
                }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    app.toast("Copied the \(site.name) version")
                } label: { Label("Copy", systemImage: "doc.on.doc") }
                    .buttonStyle(BarButtonStyle())
                Button {
                    model.open(site)
                } label: { Label("Open \(site.name) to Post", systemImage: "arrow.up.forward.app") }
                    .buttonStyle(BarButtonStyle())
                    .disabled(model.shaping)
            }
        }
        .padding(14)
        .background(theme.ink.opacity(0.045), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
