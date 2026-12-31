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
        /// It is about the thing under the agent's glass: the question opens out of it.
        var onPage = false
        /// Whose step it is about, when it is about a step.
        var caller: ToolCaller?
    }

    /// How the last piece of work ended. Said for a moment, then gone.
    enum Outcome { case done, stopped }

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

    /// The page it works in is out of sight: you are on another tab, or on another desk than its own.
    var inBackground: Bool {
        guard session != nil else { return false }
        let browser = AppModel.shared.browser
        if let workDeskID, browser.deskID != workDeskID { return true }
        return workingTab != nil && !shows(in: browser)
    }

    /// The tab it works in, wherever that is.
    var workingTab: WebTab? {
        workingTabID.flatMap(tab)
    }

    private func tab(_ id: String) -> WebTab? {
        let app = AppModel.shared
        return app.desks.lazy.flatMap(\.tabs).first { $0.id == id } ?? app.ghostDesk?.tabs.first { $0.id == id }
    }

    /// The page it works in is on screen in this window.
    func shows(in browser: BrowserModel) -> Bool {
        guard let id = workingTabID, session != nil || outcome != nil, !browser.inMail else { return false }
        return browser.currentSplit?.tabs.contains(id) ?? (browser.tab?.id == id)
    }

    /// The address bar of this window speaks for the agent: its page is here, or it has none (its tab was closed, or it
    /// did not begin in one yet) and this is the window in front. So Stop and Hand Back are always somewhere.
    func speaks(in browser: BrowserModel) -> Bool {
        shows(in: browser) || (session != nil && workingTab == nil && browser === AppModel.shared.browser)
    }

    /// The question on screen is drawn on the page, by the button it is about.
    func asksOnPage(in browser: BrowserModel) -> Bool {
        approval?.onPage == true && !takenOver && shows(in: browser) && glass.look.size.width > 1
    }

    func working(in tab: WebTab, for caller: ToolCaller) {
        places[caller] = Place(tabID: tab.id, deskID: tab.desk.id, at: Date())
        tab.quietSince = .now
        if self.caller == caller { workingTabID = tab.id }
    }

    /// Where a caller works. It stays with its tab, also when you go and look at another one, and also when another
    /// agent had a turn in between. When that tab is closed it is told so: it never goes on in the one you have open.
    enum Held { case nowhere, tab(WebTab), closed(desk: String) }
    private struct Place { var tabID: String; var deskID: String; var at: Date }
    @ObservationIgnored private var places: [ToolCaller: Place] = [:]

    func held(for caller: ToolCaller) -> Held {
        guard let place = places[caller], isKept(caller, place) else { return .nowhere }
        return tab(place.tabID).map(Held.tab) ?? .closed(desk: place.deskID)
    }

    /// The Assistant and plugins begin anew after a long quiet, in the tab that is open then. A program outside Kea may
    /// think for an hour: it keeps its tab as long as it is connected.
    private func isKept(_ caller: ToolCaller, _ place: Place) -> Bool {
        if case .agent(_, .connection(let id)) = caller { return AppModel.shared.mcp.clients.contains { $0.id == id } }
        return Date().timeIntervalSince(place.at) < 600
    }

    /// It is in the middle of a step in this tab.
    func isActing(in tab: WebTab) -> Bool { stepping && caller != nil && workingTabID == tab.id }

    /// What it clicked opened another tab.
    func goesOn(in tab: WebTab) { if let caller { working(in: tab, for: caller) } }

    /// You went to another tab or desk in this window. The one an agent works in moves behind the page you see.
    func moved(in browser: BrowserModel) {
        guard session != nil, let tab = workingTab, !shows(in: browser), tab.shownBy == nil || tab.shownBy == ObjectIdentifier(browser) else { return }
        glass.outOfSight()
        browser.stage(tab)
    }

    /// What the user sees of an agent at work in the page.
    let glass = AgentGlass()
    /// The user pressed Pause: the step under way waits where it is.
    private(set) var paused = false
    private(set) var outcome: Outcome?
    /// Counts the stops, so that work begun before one can tell it is over.
    @ObservationIgnored private(set) var stops = 0
    /// What the count was when the step under way was asked for.
    @ObservationIgnored private(set) var turn = 0
    /// Counts the chats that were ended while the Assistant may have been at work.
    @ObservationIgnored private var chats = 0
    /// The chat it was asked for in. Nil: another agent asked.
    @ObservationIgnored private var turnChat: Int?
    /// A step is being done right now.
    @ObservationIgnored private var stepping = false

    /// The step with this count may go on: nobody stopped it since it was asked for.
    func holds(_ token: Int) -> Bool { stops == token && (turnChat == nil || turnChat == chats) }
    @ObservationIgnored private var caller: ToolCaller?
    @ObservationIgnored private var outcomeTask: Task<Void, Never>?

    @ObservationIgnored private var waiting: [(Approval, CheckedContinuation<Answer, Never>)] = []
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    @ObservationIgnored private var lastEscape = Date.distantPast

    private var assistant: AgentRun? { AppModel.shared.assistant?.run }

    init() { glass.gate = self }

    // MARK: Acting

    /// Runs one agent step. Steps from every agent run one after another.
    /// `what` and `done` say it to the user: "Reading the page", "Read the page".
    func run(_ caller: ToolCaller, _ what: String, done: String? = nil, _ work: @escaping @MainActor () async -> ToolOutput) async -> ToolOutput {
        let previous = tail
        // From here on a stop counts for this step, also while it waits for its turn.
        let turn = stops, chat = chats
        if refusedAfterStop(caller) { return Self.stoppedNote }
        asking[caller, default: 0] += 1
        defer { asking[caller] = asking[caller].flatMap { $0 > 1 ? $0 - 1 : nil } }
        func isOver() -> Bool { stops != turn || (caller == .assistant && chats != chat) }
        let task = Task { @MainActor () -> ToolOutput in
            await previous?.value
            // Paused: it waits for its turn. A program outside Kea is told after a while, before it gives up by itself.
            let asked = Date()
            while self.paused, !isOver() {
                if caller != .assistant, Date().timeIntervalSince(asked) > 45 { return .error("The user has paused Kea's agents. Wait a while, then try again.") }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if isOver() { return Self.stoppedNote }
            if self.takenOver { return Self.takenOverNote }
            // Another one's turn: it goes on where it was itself, not where the last one was.
            if case .tab(let tab) = self.held(for: caller) { self.workingTabID = tab.id } else { self.workingTabID = nil }
            self.places[caller]?.at = Date()
            self.places = self.places.filter { self.isKept($0.key, $0.value) }
            self.caller = caller
            self.turn = turn
            self.turnChat = caller == .assistant ? chat : nil
            self.stepping = true
            self.outcomeTask?.cancel()
            self.outcome = nil
            self.session = caller.asker
            self.sessionIsAssistant = caller == .assistant
            if case .agent(let name, _) = caller {
                AppModel.shared.noteAgent(name)
                self.workDeskID = AppModel.shared.fixedDesk(forAgent: name)?.id
            } else {
                self.workDeskID = nil
            }
            self.idleTask?.cancel()
            self.say(caller, doing: what, done: done)
            let output = await work()
            self.stepping = false
            // Stopped meanwhile: the session is over and stays over.
            guard !isOver() else { return output }
            self.activity = ""
            self.scheduleIdle()
            return output
        }
        tail = Task { _ = await task.value }
        return await task.value
    }

    static let takenOverNote = ToolOutput.error("The user has taken over the page. Stop here and wait: do not act until the user hands the page back.")

    static let stoppedNote = ToolOutput.error("The user pressed Stop in Kea, so this step was not finished. End the task and say where you got to. Go on only if the user asks you to after this, and then wait 10 seconds before the next step.")
    /// Steps that were asked for and not answered yet.
    @ObservationIgnored private var asking: [ToolCaller: Int] = [:]
    /// Agents from outside that you stopped, since when, and whether they heard it. Kea can't call them, so one that
    /// was thinking hears it at its next step.
    @ObservationIgnored private var stopped: [ToolCaller: (at: Date, told: Bool)] = [:]
    /// An agent can come back on a new connection, under any name (`kea call` makes a new one for every step). So
    /// after a stop nobody new gets in until it has been quiet, and one with a stopped agent's name hears it later too.
    @ObservationIgnored private var newcomers: (at: Date, told: Bool, names: Set<String>)?
    @ObservationIgnored private var letIn: Set<ToolCaller> = []

    /// An agent that just tries again after a stop does not get back in: it has to be quiet for a while first.
    private func refusedAfterStop(_ caller: ToolCaller) -> Bool {
        if let mark = stopped[caller] {
            guard Date().timeIntervalSince(mark.at) < (mark.told ? 10 : 90) else { stopped[caller] = nil; letIn.insert(caller); return false }
            stopped[caller] = (Date(), true)
            newcomers?.at = Date()
            return true
        }
        guard case .agent(let name, .connection) = caller, let mark = newcomers, !letIn.contains(caller) else { return false }
        let since = Date().timeIntervalSince(mark.at)
        guard since < (!mark.told && mark.names.contains(name) ? 90 : 10) else {
            letIn.insert(caller)
            if since >= 90 || mark.told { newcomers = nil; letIn = [] }
            return false
        }
        newcomers = (Date(), true, mark.names)
        return true
    }

    /// What is told when a step was cut short, by a stop or by the user taking the page.
    func cutShort(_ token: Int) -> ToolOutput {
        holds(token) && takenOver ? Self.takenOverNote : Self.stoppedNote
    }

    /// Says what is going on: in the address bar, and in the Assistant's list of steps.
    func say(_ caller: ToolCaller, doing: String, done: String? = nil, picture: Data? = nil) {
        activity = doing
        if caller == .assistant { assistant?.tell(AgentRun.Telling(doing: doing, done: done, picture: picture)) }
    }

    func show(_ caller: ToolCaller, picture: Data) {
        if caller == .assistant { assistant?.tell(AgentRun.Telling(picture: picture)) }
    }

    private func scheduleIdle() {
        idleTask?.cancel()
        // Counted from the end of a step, never in the middle of one.
        guard !stepping, session != nil else { return }
        idleTask = Task { [weak self] in
            // No step for a while: the page goes back to its place. A program outside Kea never says it is done.
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.isBusy { return }
            self.glass.leave()
            try? await Task.sleep(nanoseconds: 14_000_000_000)
            guard !Task.isCancelled, !self.isBusy else { return }
            self.over()
        }
    }

    /// Still at it, or waiting for the user.
    private var isBusy: Bool { (sessionIsAssistant && assistant?.state.isActive == true) || takenOver || paused || stepping || approval != nil }

    /// Nobody works in the page any more.
    private func over() {
        idleTask?.cancel()
        glass.leave()
        glass.freeze(false)
        for browser in AppModel.shared.browsers { (browser.window?.firstResponder as? KeaWebView)?.returnKeyboard() }
        session = nil
        caller = nil
        activity = ""
        paused = false
        workDeskID = nil
        if outcome == nil { workingTabID = nil }
    }

    /// Says how it ended for a moment.
    private func end(_ how: Outcome) {
        outcomeTask?.cancel()
        outcome = how
        outcomeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: how == .done ? 2_200_000_000 : 1_600_000_000)
            guard !Task.isCancelled, let self else { return }
            self.outcome = nil
            if self.session == nil { self.workingTabID = nil }
        }
    }

    /// The Assistant finished or was stopped.
    func assistantEnded() {
        // The next thing you ask of it begins in the tab you have open then, also when another agent had the last step.
        places[.assistant] = nil
        guard !takenOver, session != nil, sessionIsAssistant else { return }
        if assistant?.state == .finished { end(.done) }
        over()
    }

    /// The chat was begun anew, or the Assistant was turned off. What it was doing in the page stops with it, also a
    /// step that still waits for its turn. Agents from outside go on.
    func assistantDropped() {
        chats += 1
        places[.assistant] = nil
        for (item, _) in waiting where item.caller == .assistant { answer(item.id, .deny) }
        guard session != nil, sessionIsAssistant else { return }
        clearWait()
        over()
    }

    private func clearWait() {
        takenOver = false
        waitingReason = nil
        humanCheckHost = nil
        waitingTabID = nil
    }

    /// A tab is gone. A question about something in it has nothing to be about any more.
    func closed(_ tab: WebTab) {
        guard tab.id == workingTabID else { return }
        glass.outOfSight()
        endHungPage(tab)
        for (item, _) in waiting where item.onPage { answer(item.id, .deny) }
    }

    /// A page that does not answer any more never answers the step that waits for it either, and every agent stands in
    /// line behind that step. So its process ends, and the page opens again.
    private func endHungPage(_ tab: WebTab?) { if let tab, tab.hangs { tab.reloadHungPage() } }

    // MARK: Pause

    func pause() {
        guard session != nil, !paused, !takenOver, approval == nil else { return }
        paused = true
        glass.freeze(true)
        if sessionIsAssistant { assistant?.pause("Paused") }
    }

    func goOn() {
        guard paused else { return }
        paused = false
        glass.freeze(false)
        // Nobody touched the page, so there is nothing to tell the model.
        if sessionIsAssistant { assistant?.resume(note: nil) }
        scheduleIdle()
    }

    /// The page is the user's now.
    private func yield() {
        takenOver = true
        paused = false
        glass.freeze(false)
        glass.leave()
        waitingTabID = workingTabID ?? AppModel.shared.browser.tab?.id
    }

    // MARK: The user takes over

    /// The user clicked, scrolled or typed in the page.
    func userActed() {
        guard session != nil, !takenOver else { return }
        yield()
        waitingReason = nil
        assistant?.pause("You took over")
    }

    /// Something only the user can do came up (a human check, a password field, a message box).
    func userNeeded(_ reason: String) {
        guard session != nil else { return }
        yield()
        waitingReason = reason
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
        clearWait()
        assistant?.resume()
        scheduleIdle()
    }

    func stopAll() {
        stops += 1
        places[.assistant] = nil
        // One that was stopped a moment ago stays out when you press it again, for whichever agent.
        let before = newcomers.flatMap { Date().timeIntervalSince($0.at) < 90 ? $0 : nil }
        newcomers = (Date(), before?.told ?? true, before?.names ?? [])
        letIn = []
        for case .agent(let name, let origin) in Set(places.keys).union(asking.keys).union(caller.map { [$0] } ?? []) {
            let agent = ToolCaller.agent(name, origin)
            // One in the middle of a step hears it as the answer to that step.
            stopped[agent] = (Date(), asking[agent] != nil)
            guard case .connection = origin else { continue }
            newcomers = (Date(), (newcomers?.told ?? true) && asking[agent] != nil, (newcomers?.names ?? []).union([name]))
        }
        endHungPage(workingTab)
        assistant?.stop()
        if session != nil { end(.stopped) }
        for (_, waiter) in waiting { waiter.resume(returning: .deny) }
        waiting.removeAll()
        approval = nil
        clearWait()
        over()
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
    /// `onPage`: about the thing under the agent's glass, so the question opens out of it.
    func ask(_ caller: ToolCaller, title: String, reason: String, allowLabel: String = "Allow Once", onPage: Bool = false) async -> Bool {
        await choose(Approval(who: caller.asker, title: title, reason: reason, allowLabel: allowLabel, onPage: onPage, caller: caller)) != .deny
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
        let (item, waiter) = waiting.remove(at: index)
        approval = waiting.first?.0
        // You scrolled to look before you said yes: that yes also hands the page back.
        if item.onPage, choice != .deny, takenOver, waitingReason == nil { handBack() }
        waiter.resume(returning: choice)
        // The quiet was not counted while the question was open.
        scheduleIdle()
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
