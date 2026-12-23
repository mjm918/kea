import Foundation
import KeaCore
import Observation

/// The AI providers the user has, and who does which job. Apple's model on this Mac and Claude are built in;
/// the others are added in Settings › AI. Keys stay in the Keychain and requests leave from Kea itself.
@MainActor @Observable
final class AIHub {
    static let shared = AIHub()
    private var app: AppModel { .shared }

    /// Claude's own list of models, once Claude was asked.
    private(set) var claudeModels: [AIModel] = ClaudeModels.builtIn
    /// Providers being asked right now, by kind.
    private(set) var busy: Set<AIKind> = []
    /// What went wrong the last time a provider was asked.
    private(set) var problems: [AIKind: String] = [:]
    /// Providers whose key is in the Keychain. Kept here so the screen does not ask the Keychain over and over.
    private(set) var keyed: Set<AIKind> = []

    private init() {
        for kind in AIKind.added where !key(kind).isEmpty { keyed.insert(kind) }
    }

    /// Talks to model servers only: no cookies, nothing kept, and it never follows a server that points elsewhere,
    /// so a key is never carried to another address.
    private static let web: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private static func keyName(_ kind: AIKind) -> String { "ai-key-" + kind.rawValue }
    /// Where Kea keeps which server a key was typed for. Only for the providers whose address the user types.
    private static func serverName(_ kind: AIKind) -> String { "ai-key-server-" + kind.rawValue }

    /// The key for a provider. A key typed for a local or custom server goes with that server only: when the
    /// saved address names another server, or it is not known which server the key was typed for, no key is given out.
    func key(_ kind: AIKind) -> String {
        if kind == .claude { return app.apiKey() }
        let secret = Keychain.read(Self.keyName(kind))
        guard kind.asksAddress, !secret.isEmpty else { return secret }
        guard let base = provider(kind)?.base, AIAddress.sameServer(Keychain.read(Self.serverName(kind)), base) else { return "" }
        return secret
    }

    func provider(_ kind: AIKind) -> AISavedProvider? { app.settings.aiProviders.first { $0.kind == kind } }

    // MARK: Who does a job

    /// The providers that can do a job right now.
    func ready() -> [AIReady] {
        var out: [AIReady] = []
        if app.hasAPIKey {
            out.append(AIReady(id: AIKind.claude.rawValue, kind: .claude, onThisMac: false, small: AIPlanner.claudeSmall, middle: AIPlanner.claudeMiddle))
        }
        for one in app.settings.aiProviders where !one.base.isEmpty && (!one.kind.needsKey || keyed.contains(one.kind)) {
            out.append(AIReady(id: one.id, kind: one.kind, onThisMac: one.onThisMac, small: one.model, middle: one.model))
        }
        return out
    }

    /// True when some provider outside this Mac is set up. The mail switch "AI outside this Mac may read…" needs one.
    var hasOutside: Bool { ready().contains { !$0.onThisMac && !$0.small.isEmpty } }

    func choice(for job: AIJob) -> AIChoice { AIChoice(app.settings.aiJobs[job.rawValue]) }

    // MARK: The Assistant

    /// The provider the Assistant runs on, when that is not Claude. Nil when it was removed or has no model picked:
    /// the Assistant is then back on Claude.
    var assistantProvider: AISavedProvider? {
        guard let kind = AIKind(rawValue: app.settings.assistantWith), kind != .claude, kind != .apple, let one = provider(kind),
              !one.base.isEmpty, !one.model.isEmpty, !kind.needsKey || keyed.contains(kind) else { return nil }
        return one
    }

    /// The providers other than Claude that the Assistant could run on: set up, with a model picked.
    var assistantOthers: [AIReady] { ready().filter { $0.kind != .claude && !$0.small.isEmpty } }

    /// "Claude", or the name of the provider the Assistant runs on.
    var assistantName: String { assistantProvider?.kind.title ?? "Claude" }

    /// The model the Assistant talks with for jobs on pages. Nil when none is set up.
    func assistantClient() -> (any ChatModel)? {
        if let one = assistantProvider { return OpenAIChatClient(base: one.base, key: key(one.kind), model: one.model) }
        let key = app.apiKey()
        guard !key.isEmpty else { return nil }
        return ClaudeClient(config: ClaudeConfig(apiKey: key, model: app.settings.model, effort: app.settings.effort))
    }

    /// What the picker in Settings holds: "claude|model" for each of Claude's models, "kind|model" for each other provider that is ready.
    var assistantPick: String {
        get {
            if let one = assistantProvider { return one.kind.rawValue + "|" + one.model }
            return AIKind.claude.rawValue + "|" + app.settings.model
        }
        set {
            guard let bar = newValue.firstIndex(of: "|") else { return }
            let kind = String(newValue[..<bar]), model = String(newValue[newValue.index(after: bar)...])
            if kind == AIKind.claude.rawValue {
                app.settings.assistantWith = ""
                if !model.isEmpty { app.settings.model = model }
            } else {
                app.settings.assistantWith = kind
            }
            app.save()
        }
    }

    func choose(_ choice: AIChoice, for job: AIJob) {
        app.settings.aiJobs[job.rawValue] = choice == .automatic ? nil : choice.saved
        app.save()
    }

    /// Who does this job for this much text.
    /// - Parameter outsideAllowed: whether what the model reads may leave this Mac.
    /// - Parameter preferOutside: the person asked for a model outside this Mac to do this job, so Automatic takes one where it may.
    func pick(job: AIJob, length: Int, outsideAllowed: Bool, preferOutside: Bool = false) -> AIPick? {
        AIPlanner.pick(job: job, choice: choice(for: job), length: length, macReady: app.onDevice.ready, macRoom: MailSmart.macRoom,
                       ready: ready(), outsideAllowed: outsideAllowed, preferOutside: preferOutside)
    }

    /// One question, one answer, from whoever was picked.
    func run(_ pick: AIPick, system: String, prompt: String) async throws -> String {
        switch pick.kind {
        case .apple:
            return try await app.onDevice.rewrite(String(prompt.prefix(MailSmart.macRoom + 1500)), instructions: system)
        case .claude:
            let client = ClaudeClient(config: ClaudeConfig(apiKey: app.apiKey(), model: pick.model, effort: "low"))
            let reply = try await client.send(system: system, tools: [], messages: [["role": "user", "content": .string(String(prompt.prefix(60_000)))]])
            return reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        default:
            guard let saved = provider(pick.kind) else { throw OpenAIStyle.Problem("\(pick.kind.title) is not set up any more.") }
            // A model on this Mac reads less in one go than the big ones outside.
            let room = saved.onThisMac ? MailSmart.localRoom : 60_000
            return try await Self.chat(base: saved.base, key: key(pick.kind), model: pick.model, system: system, user: String(prompt.prefix(room)))
        }
    }

    // MARK: Talking to a provider

    private nonisolated static func chat(base: String, key: String, model: String, system: String, user: String) async throws -> String {
        guard AIAddress.problem(base) == nil, let request = OpenAIStyle.chatRequest(base: base, key: key, model: model, system: system, user: user) else {
            throw OpenAIStyle.Problem("The address of this provider cannot be used.")
        }
        let (data, response) = try await web.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw OpenAIStyle.problem(in: data, status: status) }
        guard let text = OpenAIStyle.reply(in: data), !text.isEmpty else { throw OpenAIStyle.Problem("The model gave no answer.") }
        return text
    }

    private nonisolated static func models(base: String, key: String) async throws -> [AIModel] {
        guard AIAddress.problem(base) == nil, let request = OpenAIStyle.modelsRequest(base: base, key: key) else {
            throw OpenAIStyle.Problem(AIAddress.problem(base) ?? "The address cannot be used.")
        }
        let (data, response) = try await web.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw OpenAIStyle.problem(in: data, status: status) }
        let list = OpenAIStyle.models(in: data)
        guard !list.isEmpty else { throw OpenAIStyle.Problem("The server answered, but listed no models.") }
        return list
    }

    private static func plain(_ error: Error) -> String {
        if let known = error as? OpenAIStyle.Problem { return known.text }
        if (error as? URLError)?.code == .cannotConnectToHost || (error as? URLError)?.code == .cannotFindHost { return "Nothing answers at that address." }
        if (error as? URLError)?.code == .timedOut { return "The server did not answer in time." }
        if (error as? URLError)?.code == .appTransportSecurityRequiresSecureConnection {
            return "This address needs https. Plain http works only for this Mac, a name that ends in .local, or a network address like 192.168.1.20."
        }
        return error.localizedDescription
    }

    // MARK: Setting up

    /// Saves a provider and asks it for its models. The key goes to the Keychain. True when the provider answered.
    @discardableResult
    func connect(_ kind: AIKind, key: String?, address: String = "") async -> Bool {
        let base = kind.asksAddress ? AIAddress.tidy(address) : kind.address
        if let problem = AIAddress.problem(base) {
            problems[kind] = problem
            return false
        }
        let secret: String
        if let key {
            secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if kind.asksAddress {
            // A saved key belongs to the server it was typed for, and Kea keeps that server's address with the key.
            // Any other address does not get the key: it has to be typed again. Not knowing the server counts as another one.
            let saved = Keychain.read(Self.keyName(kind))
            if !saved.isEmpty, !AIAddress.sameServer(Keychain.read(Self.serverName(kind)), base) {
                problems[kind] = "Type the key for this address again. Kea sends a saved key only to the server it was typed for."
                return false
            }
            secret = saved
        } else {
            secret = self.key(kind)
        }
        busy.insert(kind)
        defer { busy.remove(kind) }
        do {
            let list = try await Self.models(base: base, key: secret)
            if key != nil {
                Keychain.write(Self.keyName(kind), secret)
                if kind.asksAddress { Keychain.write(Self.serverName(kind), secret.isEmpty ? "" : base) }
                if secret.isEmpty { keyed.remove(kind) } else { keyed.insert(kind) }
            }
            var saved = provider(kind) ?? AISavedProvider(kind: kind)
            saved.address = kind.asksAddress ? base : ""
            saved.models = Array(list.prefix(600))
            if !list.contains(where: { $0.id == saved.model }) { saved.model = list.count == 1 ? list[0].id : "" }
            put(saved)
            problems[kind] = nil
            return true
        } catch {
            problems[kind] = Self.plain(error)
            return false
        }
    }

    private func put(_ saved: AISavedProvider) {
        if let index = app.settings.aiProviders.firstIndex(where: { $0.kind == saved.kind }) {
            app.settings.aiProviders[index] = saved
        } else {
            app.settings.aiProviders.append(saved)
        }
        app.save()
    }

    /// The model this provider uses, picked by the user from its list.
    func setModel(_ model: String, for kind: AIKind) {
        guard var saved = provider(kind) else { return }
        // Jobs that were given this provider's model follow it to the new one.
        let old = AIChoice.model(provider: saved.id, model: saved.model).saved
        for (job, choice) in app.settings.aiJobs where choice == old && !saved.model.isEmpty {
            app.settings.aiJobs[job] = AIChoice.model(provider: saved.id, model: model).saved
        }
        saved.model = model
        put(saved)
    }

    func remove(_ kind: AIKind) {
        Keychain.write(Self.keyName(kind), "")
        Keychain.write(Self.serverName(kind), "")
        keyed.remove(kind)
        problems[kind] = nil
        app.settings.aiProviders.removeAll { $0.kind == kind }
        // Jobs that used it go back to Automatic.
        for (job, saved) in app.settings.aiJobs where saved.hasPrefix(kind.rawValue + "|") { app.settings.aiJobs[job] = nil }
        app.save()
    }

    /// Looks for a model server on this Mac (Ollama, then LM Studio) and sets it up. True when one answered.
    func findLocal() async -> Bool {
        busy.insert(.local)
        defer { busy.remove(.local) }
        for address in AIKind.localAddresses {
            guard let list = try? await Self.models(base: address, key: "") else { continue }
            var saved = provider(.local) ?? AISavedProvider(kind: .local)
            saved.address = address
            saved.models = Array(list.prefix(600))
            if !list.contains(where: { $0.id == saved.model }) { saved.model = list.count == 1 ? list[0].id : "" }
            put(saved)
            problems[.local] = nil
            return true
        }
        problems[.local] = "No model server answers on this Mac. Start Ollama or LM Studio (with its local server on), then look again."
        return false
    }

    /// Says a few words to the provider's model, to see that it answers. Returns what went wrong, or nil.
    func test(_ kind: AIKind) async -> String? {
        guard let saved = provider(kind), !saved.model.isEmpty else { return "Pick a model first." }
        busy.insert(kind)
        defer { busy.remove(kind) }
        do {
            _ = try await Self.chat(base: saved.base, key: key(kind), model: saved.model, system: "Answer with the one word: ready", user: "Are you there?")
            problems[kind] = nil
            return nil
        } catch {
            let said = Self.plain(error)
            problems[kind] = said
            return said
        }
    }

    /// Asks Claude which models the key can use. The built-in list stays when Claude cannot be asked.
    func refreshClaudeModels() async {
        let key = app.apiKey()
        guard !key.isEmpty else { return }
        var request = URLRequest(url: ClaudeModels.address)
        request.timeoutInterval = 20
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        guard let (data, response) = try? await Self.web.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else { return }
        let list = ClaudeModels.parse(data)
        if !list.isEmpty { claudeModels = list }
    }

    // MARK: For the menus

    /// What a job's menu offers: Automatic, Apple's model, Claude's models, and the model picked for each other provider.
    struct Offer: Identifiable, Equatable {
        var choice: AIChoice
        var title: String
        var note: String
        var id: String { choice.saved }
    }

    func offers(for job: AIJob) -> [Offer] {
        var out = [Offer(choice: .automatic, title: "Automatic", note: "suggested")]
        if app.onDevice.ready { out.append(Offer(choice: .apple, title: "Apple's model", note: "on this Mac · free")) }
        if app.hasAPIKey {
            let suggested = job == .sort ? AIPlanner.claudeSmall : AIPlanner.claudeMiddle
            for model in claudeModels {
                var note = ClaudeModels.size(of: model.id)
                if model.id == suggested { note += note.isEmpty ? "good for this job" : " · good for this job" }
                out.append(Offer(choice: .model(provider: AIKind.claude.rawValue, model: model.id), title: model.name, note: note))
            }
        }
        for one in ready() where one.kind != .claude && !one.small.isEmpty {
            let name = provider(one.kind)?.models.first { $0.id == one.small }?.name ?? one.small
            out.append(Offer(choice: .model(provider: one.id, model: one.small), title: name, note: one.onThisMac ? "on this Mac · free" : one.kind.title))
        }
        // A choice that is no longer offered still shows, so the menu does not look empty.
        let now = choice(for: job)
        if !out.contains(where: { $0.choice == now }), case .model(let from, let model) = now {
            let known = ready().first { $0.id == from }
            out.append(Offer(choice: now, title: model, note: known.map { $0.onThisMac ? "on this Mac · free" : $0.kind.title } ?? "not set up now"))
        }
        return out
    }
}
