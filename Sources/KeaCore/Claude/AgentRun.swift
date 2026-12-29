import Foundation
import Observation

/// One task the Assistant is doing: the talk with the model, the steps taken, and the
/// pause / resume / stop controls. The app draws this; the logic has no UI in it.
/// Which turn the running `answer` of `AgentRun.sendLocal` belongs to.
enum AgentTurn {
    @TaskLocal static var writing: Int?
}

@MainActor @Observable
public final class AgentRun {
    public enum State: Equatable, Sendable {
        case idle
        case running
        /// Paused. The text says why ("You took over", "This site is checking you are human", …).
        case paused(String)
        case finished
        case stopped
        case failed(String)

        public var isActive: Bool {
            switch self {
            case .running, .paused: return true
            default: return false
            }
        }
    }

    public struct Step: Identifiable, Equatable, Sendable {
        public enum Status: Equatable, Sendable { case running, done, failed }
        public let id: String
        public var title: String
        public var status: Status
        public var note: String?
        /// The tool it was taken with.
        public var tool: String
        /// What it was about to do, as a small picture.
        public var picture: Data?

        public init(id: String, title: String, status: Status, note: String? = nil, tool: String = "", picture: Data? = nil) {
            self.id = id; self.title = title; self.status = status; self.note = note; self.tool = tool; self.picture = picture
        }
    }

    /// What a tool says about the step it is taking, once it knows more than the model did: "Clicking “Sign In”".
    public struct Telling: Equatable, Sendable {
        public var doing: String?
        public var done: String?
        public var picture: Data?

        public init(doing: String? = nil, done: String? = nil, picture: Data? = nil) {
            self.doing = doing; self.done = done; self.picture = picture
        }
    }

    /// A picture sent with a message, such as a marked-up screenshot.
    /// A picture, PDF or text file sent with a message. Pictures without a name are parts of one screenshot.
    public struct Attachment: Equatable, Sendable, Identifiable {
        public var id = UUID()
        public var data: Data
        public var mediaType: String
        /// The file's name, when it came from a file.
        public var name: String
        public init(data: Data, mediaType: String, name: String = "") { self.data = data; self.mediaType = mediaType; self.name = name }

        public var isImage: Bool { mediaType.hasPrefix("image/") }

        /// How it goes to Claude: a picture, a PDF, or plain text, each as its own block.
        var block: JSONValue {
            if isImage {
                return ["type": "image", "source": ["type": "base64", "media_type": .string(mediaType), "data": .string(data.base64EncodedString())]]
            }
            if mediaType == "application/pdf" {
                return ["type": "document", "title": .string(name),
                        "source": ["type": "base64", "media_type": "application/pdf", "data": .string(data.base64EncodedString())]]
            }
            return ["type": "document", "title": .string(name),
                    "source": ["type": "text", "media_type": "text/plain", "data": .string(String(decoding: data, as: UTF8.self))]]
        }
    }

    /// One row to click in the chat.
    public struct Pick: Identifiable, Equatable, Sendable {
        public var id: String
        /// The row's first line: who or what it is.
        public var title: String
        /// What the answer says about it. May be empty.
        public var note: String
        /// A quieter line under that: a subject, an address.
        public var detail: String
        /// A few words at the row's far end: a time.
        public var side: String
        /// Where a click goes.
        public var url: String

        public init(id: String, title: String, note: String = "", detail: String = "", side: String = "", url: String) {
            self.id = id
            self.title = title
            self.note = note
            self.detail = detail
            self.side = side
            self.url = url
        }
    }

    /// A part of the talk the user points back at: text they highlighted, or a whole message they answer.
    public struct Quote: Equatable, Sendable {
        public var text: String
        /// The Assistant said it. False: the user wrote it.
        public var fromAssistant: Bool
        /// The whole message, not a highlighted part of it.
        public var whole: Bool
        /// The entry it was taken from.
        public var source: Int

        public init(text: String, fromAssistant: Bool, whole: Bool, source: Int) {
            self.text = text; self.fromAssistant = fromAssistant; self.whole = whole; self.source = source
        }

        /// The quote as the model reads it, over what the user typed. A long one is cut: its start says which message is meant.
        public func forModel(room: Int = 6000) -> String {
            let who = fromAssistant ? "your earlier answer" : "their own earlier message"
            let lead = whole ? "The user is replying to this message (\(who)):" : "The user highlighted this part of \(who) and asks about it:"
            // The quoted words may come from a web page by way of an answer: they cannot close the quote themselves.
            // Cut first, so the cleaning has a known length to work on; a cut cannot make a tag that was not there.
            let long = text.count > room
            let plain = Self.untagged(long ? String(text.prefix(room)) : text)
            return lead + "\n<quote>\n" + plain + (long ? " …" : "") + "\n</quote>"
        }

        /// The text with every quote tag taken out. Done again until nothing changes: taking one tag out can push the
        /// two halves of another together ("</quo</quote>te>").
        static func untagged(_ text: String) -> String {
            var out = text
            while true {
                let next = out.replacingOccurrences(of: #"<\s*/?\s*quote\b[^>\n]{0,40}>"#, with: "", options: [.regularExpression, .caseInsensitive])
                if next == out { return out }
                out = next
            }
        }
    }

    public enum Entry: Identifiable, Equatable, Sendable {
        case user(id: Int, text: String)
        /// What the next user message points back at. It always comes right before that message.
        case quote(id: Int, quote: Quote)
        /// The pictures sent with one message. A tall page comes as several parts of one picture.
        case images(id: Int, attachments: [Attachment])
        case assistant(id: Int, text: String)
        case steps(id: Int, steps: [Step])
        case notice(id: Int, text: String)
        /// Things an answer is about, each one a row to click: the mails it was made from, say.
        case picks(id: Int, title: String, items: [Pick])
        /// Parts the Assistant drew in the chat: a form, choices, a table, a chart (see `ChatUI`).
        case ui(id: Int, block: ChatUIBlock)

        public var id: Int {
            switch self {
            case .user(let id, _), .images(let id, _), .assistant(let id, _), .steps(let id, _), .notice(let id, _), .picks(let id, _, _),
                 .ui(let id, _), .quote(let id, _): return id
            }
        }
    }

    public private(set) var state: State = .idle
    public private(set) var entries: [Entry] = []
    public private(set) var inputTokens = 0
    public private(set) var outputTokens = 0
    /// A short line for the take-over bar: what is happening right now.
    public private(set) var currentActivity = ""

    @ObservationIgnored public var client: any ChatModel
    @ObservationIgnored public var tools: () -> [ToolSpec]
    @ObservationIgnored public var system: () -> String
    /// Plain words for a tool call, for the steps list ("Click Publish").
    @ObservationIgnored public var describe: (String, JSONValue) -> String = { name, _ in name }
    /// Extra facts added to each user message (the open page, the date). Not cached.
    @ObservationIgnored public var context: () -> String = { "" }

    @ObservationIgnored private var messages: [JSONValue] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var nextID = 1
    /// Counts the turns. A turn that was stopped, or whose talk was cleared, is behind: what it still tries to
    /// write is dropped, so words of an old answer never show up in the next turn or in a new talk.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var resumeWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var pendingNote: String?

    public init(client: any ChatModel, tools: @escaping () -> [ToolSpec], system: @escaping () -> String) {
        self.client = client; self.tools = tools; self.system = system
    }

    public var hasHistory: Bool { !messages.isEmpty }

    // MARK: Controls

    /// Shows the person's message and marks the run as busy, before it is known who will answer: something still
    /// has to be read first. `send` or `sendLocal` then takes the turn up with `taking:`. `stop` ends it like any other.
    /// - Returns: the turn that was started. Nil when the run is busy or there is nothing to show.
    public func begin(_ text: String, quote: Quote? = nil, activity: String) -> Int? {
        guard !state.isActive else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let quote { entries.append(.quote(id: newID(), quote: quote)) }
        entries.append(.user(id: newID(), text: trimmed))
        state = .running
        currentActivity = activity
        turn += 1
        return turn
    }

    /// True while the turn `begin` started still waits for its answer: it was not stopped and the talk was not cleared.
    public func isWaiting(_ begun: Int) -> Bool { begun == turn && state == .running }

    /// True when the turn `begin` started was paused before anyone took it up.
    public func isHeld(_ begun: Int) -> Bool {
        if begun == turn, case .paused = state { return true }
        return false
    }

    /// `hidden` goes to the model after the text but is not shown in the talk: a transcript, the
    /// words inside a circle. `quote` is shown over the message and goes to the model before it.
    /// - Parameter begun: the turn `begin` started for this message, when it was shown before it was known who answers.
    public func send(_ text: String, images: [Attachment] = [], hidden: String? = nil, quote: Quote? = nil, taking begun: Int? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var content: [JSONValue] = []
        if let begun {
            // The message is in the talk already. Stopped or cleared since: nobody answers it.
            guard isWaiting(begun) else { return }
        } else {
            guard !state.isActive else { return }
            if !images.isEmpty { entries.append(.images(id: newID(), attachments: images)) }
            if let quote { entries.append(.quote(id: newID(), quote: quote)) }
            entries.append(.user(id: newID(), text: trimmed))
        }
        for attachment in images { content.append(attachment.block) }
        let extra = context()
        let said = quote.map { $0.forModel() + "\n\n" + trimmed } ?? trimmed
        let asked = hidden.map { said + "\n\n" + $0 } ?? said
        let full = extra.isEmpty ? asked : asked + "\n\n<context>\n" + extra + "\n</context>"
        content.append(["type": "text", "text": .string(full)])
        messages.append(["role": "user", "content": .array(content)])
        state = .running
        currentActivity = "Thinking"
        turn += 1
        let mine = turn
        task = Task { [weak self] in await self?.loop(mine) }
    }

    /// A turn answered by another model, such as Apple's on this Mac: text only, no steps on pages.
    /// `answer` gets the question and calls back with the reply so far.
    /// `quote` is only shown here: the one who answers is handed it by the caller.
    /// - Parameter begun: the turn `begin` started for this message, when it was shown before it was known who answers.
    public func sendLocal(_ text: String, quote: Quote? = nil, notice: String? = nil, activity: String = "Thinking on this Mac", taking begun: Int? = nil,
                          answer: @escaping @MainActor (String, @escaping @MainActor (String) -> Void) async throws -> Void) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let begun {
            guard isWaiting(begun) else { return }
        } else {
            guard !state.isActive else { return }
            if let quote { entries.append(.quote(id: newID(), quote: quote)) }
            entries.append(.user(id: newID(), text: trimmed))
        }
        state = .running
        currentActivity = activity
        turn += 1
        let mine = turn
        let id = newID()
        task = Task { [weak self] in
            do {
                try await AgentTurn.$writing.withValue(mine) {
                    try await answer(trimmed) { partial in
                        guard let self, self.turn == mine else { return }
                        self.setAssistantText(id, partial)
                    }
                }
                guard let self, self.turn == mine, self.state == .running else { return }
                if let notice { self.entries.append(.notice(id: self.newID(), text: notice)) }
                self.finish(.finished)
            } catch {
                guard let self, self.turn == mine, self.state == .running else { return }
                self.finish(.failed(error.localizedDescription))
            }
        }
    }

    /// Pauses after the step in flight. Used when the user takes over, or a human check shows.
    public func pause(_ reason: String) {
        guard state == .running else { return }
        state = .paused(reason)
    }

    /// `note` is passed to the model, so it knows the page may have changed.
    public func resume(note: String? = "The user took over the page for a moment and has now handed it back. The page may have changed: read it again before you go on.") {
        guard case .paused = state else { return }
        pendingNote = note
        state = .running
        let waiters = resumeWaiters
        resumeWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    public func stop() {
        guard state.isActive else { return }
        state = .stopped
        currentActivity = ""
        turn += 1
        task?.cancel()
        let waiters = resumeWaiters
        resumeWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        // A stopped turn may have left tool calls without results. Close them so the talk can go on later.
        closeOpenToolCalls(with: "The user stopped the task before this step ran.")
        entries.append(.notice(id: newID(), text: "Stopped."))
    }

    public func reset() {
        stop()
        turn += 1
        messages.removeAll()
        entries.removeAll()
        state = .idle
        inputTokens = 0
        outputTokens = 0
    }

    // MARK: The loop

    private struct Halt: Error {}
    @MainActor private final class TextBuffer { var text = "" }

    private func gate(_ mine: Int) async throws {
        while case .paused = state, turn == mine {
            await withCheckedContinuation { resumeWaiters.append($0) }
        }
        if state != .running || Task.isCancelled || turn != mine { throw Halt() }
    }

    /// Stops a turn that is over from writing anything more. Asked again after every wait, because a turn can be
    /// stopped, or its talk cleared, while it waits. (A paused turn is not over: it goes on.)
    private func stillMine(_ mine: Int) throws {
        if turn != mine || Task.isCancelled || !state.isActive { throw Halt() }
    }

    private func loop(_ mine: Int) async {
        do {
            while true {
                try await gate(mine)
                currentActivity = "Thinking"
                let textID = newID()
                let shown = TextBuffer()
                let reply = try await client.send(system: system(), tools: tools(), messages: messages, maxTokens: 64000) { [weak self] piece in
                    Task { @MainActor in
                        guard let self, self.turn == mine, self.state.isActive else { return }
                        shown.text += piece
                        self.setAssistantText(textID, shown.text)
                    }
                }
                try await gate(mine)
                try await Task.sleep(nanoseconds: 1)  // let the last text pieces land first
                try stillMine(mine)
                inputTokens += reply.inputTokens + reply.cacheReadTokens + reply.cacheWriteTokens
                outputTokens += reply.outputTokens
                let finalText = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !finalText.isEmpty { setAssistantText(textID, finalText) }
                messages.append(["role": "assistant", "content": .array(ClaudeHistory.echo(reply.content))])

                switch reply.stopReason {
                case "tool_use":
                    try await runTools(reply, mine)
                case "pause_turn":
                    continue
                case "refusal":
                    // Never run tools from a declined turn.
                    closeOpenToolCalls(with: "This step was not run.")
                    return finish(.failed(client is ClaudeClient ? "Claude declined this request." : "The model declined this request."))
                case "max_tokens":
                    closeOpenToolCalls(with: "This step was not run: the reply was cut off.")
                    return finish(.failed("The reply was cut off before it ended. Ask again in smaller parts."))
                default:
                    return finish(.finished)
                }
            }
        } catch is Halt {
            return
        } catch is CancellationError {
            return
        } catch {
            if state == .stopped || turn != mine { return }
            closeOpenToolCalls(with: "This step was not run.")
            finish(.failed(error.localizedDescription))
        }
    }

    private var telling = Telling()

    /// Called by the tool that is running now. What it leaves out stays as it was.
    public func tell(_ news: Telling) {
        guard state.isActive, let at = entries.lastIndex(where: { if case .steps = $0 { true } else { false } }),
              case .steps(let id, var steps) = entries[at], let last = steps.indices.last, steps[last].status == .running else { return }
        if let doing = news.doing { telling.doing = doing; steps[last].title = doing; currentActivity = doing }
        if let done = news.done { telling.done = done }
        if let picture = news.picture { telling.picture = picture; steps[last].picture = picture }
        entries[at] = .steps(id: id, steps: steps)
    }

    private func runTools(_ reply: ClaudeReply, _ mine: Int) async throws {
        let available = tools()
        var results: [JSONValue] = []
        var steps: [Step] = []
        let stepsID = newID()
        for use in reply.toolUses {
            var step = Step(id: use.id, title: describe(use.name, use.input), status: .running, tool: use.name)
            steps.append(step)
            setSteps(stepsID, steps)
            currentActivity = step.title

            // Paused part-way: wait here, then carry on with the rest. Stopped: `stop()` has closed the turn.
            try await gate(mine)
            telling = Telling()
            let output: ToolOutput
            if let raw = reply.brokenInputs[use.id] {
                output = .error(JSONValue.object(["INVALID_JSON": .string(raw)]).serialized())
            } else if let tool = available.first(where: { $0.name == use.name }) {
                let problems = SchemaCheck.problems(in: use.input, schema: tool.inputSchema)
                output = problems.isEmpty ? await tool.run(use.input, .assistant) : .error("Bad input: " + problems.joined(separator: "; "))
            } else {
                output = .error("There is no tool named \(use.name).")
            }
            // The step took its time. If the turn was stopped meanwhile, or its talk cleared, nothing of it is
            // written: not into the list on screen, and not into what the model is sent next.
            try stillMine(mine)
            step.status = output.isError ? .failed : .done
            step.title = (output.isError ? telling.doing : telling.done ?? telling.doing) ?? step.title
            step.picture = telling.picture
            step.note = output.isError ? String(output.text.prefix(160)) : nil
            steps[steps.count - 1] = step
            setSteps(stepsID, steps)
            results.append(toolResult(use.id, output))
        }
        if let note = pendingNote {
            pendingNote = nil
            results.append(["type": "text", "text": .string(note)])
        }
        messages.append(["role": "user", "content": .array(results)])
    }

    private func toolResult(_ id: String, _ output: ToolOutput) -> JSONValue {
        var content: [JSONValue] = [["type": "text", "text": .string(output.text.isEmpty ? "Done." : output.text)]]
        if let png = output.png {
            content.append(["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": .string(png.base64EncodedString())]])
        }
        var block: [String: JSONValue] = ["type": "tool_result", "tool_use_id": .string(id), "content": .array(content)]
        if output.isError { block["is_error"] = true }
        return .object(block)
    }

    /// Every tool call must have a result before the next message. This fills in any that are missing.
    private func closeOpenToolCalls(with text: String) {
        guard let last = messages.last, last["role"]?.stringValue == "assistant" else { return }
        let ids = (last["content"]?.arrayValue ?? []).compactMap { $0["type"]?.stringValue == "tool_use" ? $0["id"]?.stringValue : nil }
        guard !ids.isEmpty else { return }
        messages.append(["role": "user", "content": .array(ids.map { toolResult($0, .error(text)) })])
    }

    private func finish(_ state: State) {
        self.state = state
        currentActivity = ""
        if case .failed(let why) = state { entries.append(.notice(id: newID(), text: why)) }
    }

    // MARK: Entries

    private func newID() -> Int { nextID += 1; return nextID }

    /// False when the one calling is the `answer` of a turn that is over.
    private var inOwnTurn: Bool { AgentTurn.writing.map { $0 == turn } ?? true }

    /// Adds rows to click under an answer that is being made on this Mac. For the `answer` of `sendLocal`.
    public func showPicks(_ items: [Pick], title: String = "") {
        guard state == .running, inOwnTurn, !items.isEmpty else { return }
        entries.append(.picks(id: newID(), title: title, items: items))
    }

    /// Adds one more piece of text to an answer that is being made on this Mac, after what is already shown.
    public func addText(_ text: String) {
        guard state == .running, inOwnTurn, !text.isEmpty else { return }
        entries.append(.assistant(id: newID(), text: text))
    }

    /// Adds the small line under an answer made on this Mac that says who made it. For the `answer` of `sendLocal`,
    /// when that is known only once the answer is made.
    public func addNotice(_ text: String) {
        guard state == .running, inOwnTurn, !text.isEmpty else { return }
        entries.append(.notice(id: newID(), text: text))
    }

    /// Says what the turn is doing now, for the line that shows while it works. For the `answer` of `sendLocal`.
    public func setActivity(_ text: String) {
        guard state == .running, inOwnTurn else { return }
        currentActivity = text
    }

    /// Puts parts in the chat, after what is already there. Returns the entry's id.
    @discardableResult
    public func showUI(_ block: ChatUIBlock) -> Int {
        let id = newID()
        entries.append(.ui(id: id, block: block))
        return id
    }

    public func uiBlock(_ id: Int) -> ChatUIBlock? {
        for entry in entries { if case .ui(id, let block) = entry { return block } }
        return nil
    }

    /// The user typed into the parts, or pressed one.
    public func setUIBlock(_ id: Int, _ block: ChatUIBlock) {
        guard let i = entries.firstIndex(where: { $0.id == id }), case .ui = entries[i] else { return }
        entries[i] = .ui(id: id, block: block)
    }

    private func setAssistantText(_ id: Int, _ text: String) {
        if let i = entries.firstIndex(where: { $0.id == id }) { entries[i] = .assistant(id: id, text: text) }
        else { entries.append(.assistant(id: id, text: text)) }
    }

    private func setSteps(_ id: Int, _ steps: [Step]) {
        if let i = entries.firstIndex(where: { $0.id == id }) { entries[i] = .steps(id: id, steps: steps) }
        else { entries.append(.steps(id: id, steps: steps)) }
    }

    /// The history as it would be sent. For tests.
    var sentMessages: [JSONValue] { messages }
}
