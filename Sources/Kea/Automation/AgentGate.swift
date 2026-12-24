import AppKit
import KeaCore
import Observation
import UserNotifications

/// The rules around agents acting in the window: one acts at a time, the user can take over
/// at any moment, and risky steps wait for a click that only the user can make.
@MainActor @Observable
final class AgentGate {
    struct Approval: Identifiable, Equatable {
        let id = UUID()
        /// "The Assistant", "Claude Code", …
        var who: String
        /// What it wants to do, in plain words.
        var title: String
        var reason: String
        var allowLabel: String
        /// Offers Always Allow as well, so Kea need not ask again.
        var canRemember = false
    }

    /// What the user chose on an approval card.
    enum Answer { case deny, once, always }

    /// The card on screen. Only a real click on it answers it.
    private(set) var approval: Approval?
    /// Who has been acting lately. The take-over bar shows while this is set.
    private(set) var session: String?
    /// True while the one acting is Kea's own Assistant. Never read from the name: a program can give any name.
    private(set) var sessionIsAssistant = false
    private(set) var activity = ""
    /// The user has the page. Agents wait.
    private(set) var takenOver = false
    /// Why the agent is waiting for the user, when it is not a plain take-over.
    private(set) var waitingReason: String?
    /// The site asking whether the visitor is human, while the user is passing its check.
    private(set) var humanCheckHost: String?
    /// The tab the user is needed in.
    private(set) var waitingTabID: String?
    /// The tab the agent is working in.
    private(set) var workingTabID: String?
    /// The desk the agent was given in Settings › Agents. Nil: it works in the desk on screen.
    private(set) var workDeskID: String?

    /// The desk it works in, when that is a fixed one.
    var workDesk: Desk? { workDeskID.flatMap { id in AppModel.shared.desks.first { $0.id == id } } }

    /// The agent works in a desk of its own and you are on another: its page is out of sight.
    var inBackground: Bool {
        guard let workDeskID, session != nil else { return false }
        return AppModel.shared.browser.deskID != workDeskID
    }

    func working(in tab: WebTab) { workingTabID = tab.id }
    /// Where the agent's pointer is, in the page's own points from the top left.
    private(set) var cursor: CGPoint?
    private(set) var clickCount = 0

    @ObservationIgnored private var waiting: [(Approval, CheckedContinuation<Answer, Never>)] = []
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    @ObservationIgnored private var lastEscape = Date.distantPast

    private var assistant: AgentRun? { AppModel.shared.assistant?.run }

    // MARK: Acting

    /// Runs one agent step. Steps from every agent run one after another.
    func run(_ caller: ToolCaller, _ what: String, _ work: @escaping @MainActor () async -> ToolOutput) async -> ToolOutput {
        let previous = tail
        let task = Task { @MainActor () -> ToolOutput in
            await previous?.value
            if self.takenOver {
                return .error("The user has taken over the page. Stop here and wait: do not act until the user hands the page back.")
            }
            self.session = caller.asker
            self.sessionIsAssistant = caller == .assistant
            if case .agent(let name, _) = caller {
                AppModel.shared.noteAgent(name)
                self.workDeskID = AppModel.shared.fixedDesk(forAgent: name)?.id
            } else {
                self.workDeskID = nil
            }
            self.activity = what
            self.idleTask?.cancel()
            let output = await work()
            self.activity = ""
            self.scheduleIdle()
            return output
        }
        tail = Task { _ = await task.value }
        return await task.value
    }

    private func scheduleIdle() {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.assistant?.state.isActive == true || self.takenOver || self.approval != nil { return }
            self.session = nil
            self.cursor = nil
            self.workingTabID = nil
            self.workDeskID = nil
        }
    }

    func pointer(at point: CGPoint) { cursor = point }
    func clicked() { clickCount += 1 }

    /// The Assistant finished or was stopped.
    func assistantEnded() {
        guard !takenOver, approval == nil else { return }
        scheduleIdle()
    }

    // MARK: The user takes over

    /// The user clicked, scrolled or typed in the page.
    func userActed() {
        guard session != nil, !takenOver else { return }
        takenOver = true
        waitingReason = nil
        waitingTabID = workingTabID ?? AppModel.shared.browser.tab?.id
        assistant?.pause("You took over")
    }

    /// Something only the user can do came up (a human check, a password field, a message box).
    func userNeeded(_ reason: String) {
        guard session != nil else { return }
        takenOver = true
        waitingReason = reason
        waitingTabID = workingTabID ?? AppModel.shared.browser.tab?.id
        assistant?.pause(reason)
        // A test copy does not bounce in the Dock: that calls the person at the Mac over to a test window.
        if ProcessInfo.processInfo.environment["KEA_UI_TEST"] != "1" { NSApp.requestUserAttention(.informationalRequest) }
    }

    func humanCheckAppeared(_ check: BotCheck) {
        switch check {
        case .wall:
            guard session != nil, humanCheckHost == nil else { return }
            let browser = AppModel.shared.browser
            let page = AppModel.shared.desks.lazy.flatMap(\.tabs).first { $0.id == self.workingTabID } ?? browser.tab
            let host = page?.displayHost ?? "This site"
            userNeeded("\(host) wants to check that you’re human. Pass the check, then hand the page back.")
            humanCheckHost = host
            notify(title: "Your turn on \(host)", body: "A human check needs you. \(session ?? "The agent") is paused.")
        case .widget, .none: break
        }
    }

    /// The task that is paused, in the user's own words: their last message to the Assistant.
    var pausedTask: String? {
        guard session != nil, sessionIsAssistant, let run = assistant else { return nil }
        for entry in run.entries.reversed() { if case .user(_, let text) = entry { return text } }
        return nil
    }

    /// A macOS notification, only when Kea is not the app in front.
    private func notify(title: String, body: String) {
        guard !NSApp.isActive, Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            center.add(UNNotificationRequest(identifier: "kea.your-turn", content: content, trigger: nil))
        }
    }

    func handBack() {
        guard takenOver else { return }
        takenOver = false
        waitingReason = nil
        humanCheckHost = nil
        waitingTabID = nil
        assistant?.resume()
        scheduleIdle()
    }

    func stopAll() {
        assistant?.stop()
        for (_, waiter) in waiting { waiter.resume(returning: .deny) }
        waiting.removeAll()
        approval = nil
        takenOver = false
        waitingReason = nil
        humanCheckHost = nil
        waitingTabID = nil
        session = nil
        cursor = nil
        activity = ""
        workingTabID = nil
        workDeskID = nil
    }

    /// Esc twice, quickly, stops every agent.
    func escapePressed() -> Bool {
        guard session != nil else { return false }
        let now = Date()
        defer { lastEscape = now }
        if now.timeIntervalSince(lastEscape) < 0.6 {
            stopAll()
            AppModel.shared.toast("Stopped.")
            return true
        }
        return false
    }

    // MARK: Approvals

    /// Asks the user for a caller of a tool. Who asks is said in Kea's words for the caller, not in the caller's own.
    func ask(_ caller: ToolCaller, title: String, reason: String, allowLabel: String = "Allow Once") async -> Bool {
        await ask(who: caller.asker, title: title, reason: reason, allowLabel: allowLabel)
    }

    /// Shows a card and waits for the user's click. Nothing an agent or a page does can answer it.
    /// `who` is Kea's own wording. For the caller of a tool use `ask(_:title:reason:allowLabel:)`.
    func ask(who: String, title: String, reason: String, allowLabel: String = "Allow Once") async -> Bool {
        await choose(Approval(who: who, title: title, reason: reason, allowLabel: allowLabel)) != .deny
    }

    private func choose(_ item: Approval) async -> Answer {
        AppModel.shared.browser.ensureWindowVisible()
        NSApp.requestUserAttention(.informationalRequest)
        return await withCheckedContinuation { continuation in
            waiting.append((item, continuation))
            if approval == nil { approval = item }
        }
    }

    func answer(_ id: UUID, allow: Bool) {
        answer(id, allow ? .once : .deny)
    }

    func answer(_ id: UUID, _ choice: Answer) {
        guard let index = waiting.firstIndex(where: { $0.0.id == id }) else { return }
        let (_, waiter) = waiting.remove(at: index)
        approval = waiting.first?.0
        waiter.resume(returning: choice)
    }

    /// Asked once for each outside agent that connects, unless you chose Always Allow for it.
    /// Risky steps still ask each time, whatever you chose here.
    func authorize(agent name: String, evenIfOff: Bool = false) async -> Bool {
        let app = AppModel.shared
        guard app.settings.askBeforeAgentConnects || evenIfOff, !app.settings.alwaysAllowedAgents.contains(name) else { return true }
        let who = ToolCaller.outside(name)
        let choice = await choose(Approval(who: who, title: "“\(name)” wants to use Kea",
                                           reason: "It will be able to read pages and click and type in this window. Risky steps will still ask you first.",
                                           allowLabel: "Allow", canRemember: true))
        if choice == .always {
            app.settings.alwaysAllowedAgents.append(name)
            app.save()
            app.toast("Kea won’t ask again when “\(name)” connects. Change it in Settings › Agents.")
        }
        return choice != .deny
    }
}
