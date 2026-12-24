import AppKit
import KeaCore
import SwiftUI

/// The Assistant while Mail is on screen. It offers help that fits what you are looking at (a conversation,
/// a mail you are writing, or the lists) and answers from your mail instead of from a web page.
///
/// Mail's own rules hold here too: answers are made by the Mac's model, and mail text goes to Claude only
/// for accounts where you turned that on. Nothing is ever sent: a draft waits in the composer for your click.
@MainActor
enum MailAssist {
    private static var mail: MailModel { .shared }
    private static var app: AppModel { .shared }

    /// True when the Assistant should talk about mail.
    static var on: Bool { app.browser.inMail && mail.enabled && !mail.accounts.isEmpty && mail.lockProblem == nil }

    /// What is on screen in Mail.
    enum Scene {
        case writing(MailComposer)
        case reading([MailRow])
        case lists
    }

    static var scene: Scene {
        if let composer = mail.composer { return .writing(composer) }
        if mail.openID != nil, !mail.messages.isEmpty { return .reading(mail.messages) }
        return .lists
    }

    /// Which conversation and which mail being written are on screen. A message is about these as they were when it was typed.
    private static var place: String {
        (mail.openID ?? "-") + "|" + (mail.composer.map { String(ObjectIdentifier($0).hashValue) } ?? "-")
    }

    // MARK: What the panel shows

    private static let sumUp = "Sum up this conversation"
    private static let toDo = "What do I need to do here?"
    private static let draft = "Draft a reply"
    private static let catchUp = "Catch me up on unread mail"
    private static let waiting = "Who is waiting for my answer?"
    private static let receipts = "What bills and receipts came in lately?"
    private static let write = "Write this mail from my notes"
    private static let shorter = "Make it shorter"
    private static let friendlier = "Make it friendlier"

    /// Help on offer for what is on screen.
    static var ideas: [String] {
        switch scene {
        case .writing: [write, shorter, friendlier]
        case .reading: [sumUp, toDo, draft]
        case .lists: [catchUp, waiting, receipts]
        }
    }

    static var headline: String {
        switch scene {
        case .writing: "Get help with the mail you are writing."
        case .reading: "Ask about this conversation, or get a reply drafted."
        case .lists: "Ask about your mail."
        }
    }

    static var placeholder: String {
        switch scene {
        case .writing: "Say how to change this mail"
        case .reading: "Ask about this conversation"
        case .lists: "Ask about your mail"
        }
    }

    /// What the Assistant is looking at, for the line over its message box.
    static var looksAt: String {
        switch scene {
        case .writing(let composer): composer.subject.isEmpty ? composer.title : composer.subject
        case .reading(let rows): rows.first?.subject.isEmpty == false ? rows[0].subject : "This conversation"
        case .lists: "Mail · " + mail.place.title
        }
    }

    static let promise = "Answers are made on this Mac. Mail text goes to AI outside this Mac only for accounts where you turned that on. Nothing is sent without your click."

    // MARK: What a message wants

    /// The scene, as the model that reads a message is told about it.
    private static func kind(_ scene: Scene) -> MailWishReader.Scene {
        switch scene {
        case .writing: .writing
        case .reading: .reading
        case .lists: .lists
        }
    }

    /// How long the model may take to say what a message wants. After that the message is taken as what is usual
    /// for what is on screen.
    private static let wishPatience = 6.0

    /// A model on this Mac reads what a typed message wants: to be caught up, a question about all mail or about
    /// the conversation on screen, an answer to be written, a change to the draft, or nothing to do with mail.
    /// It is given the message only, never a mail. Kea keeps no lists of words that ask or order.
    /// - Returns: nil when the model gave nothing usable in time.
    static func wish(_ asked: String, scene: MailWishReader.Scene, reader: AIPick) async -> MailWishRead? {
        #if DEBUG
        if let canned = DebugState.mailWishAnswer { return MailWishReader.read(fromModel: canned, typed: asked, scene: scene) }
        #endif
        let instructions = MailWishReader.instructions(scene)
        let prompt = MailWishReader.prompt(String(asked.prefix(500)))
        let answer = await MailModel.inTime(wishPatience) {
            reader.isApple ? try? await OnDeviceModel.mailWish(prompt, instructions: instructions, scene: scene)
                           : try? await AIHub.shared.run(reader, system: instructions, prompt: prompt)
        }
        return MailWishReader.read(fromModel: answer, typed: asked, scene: scene)
    }

    /// The model that reads what a message wants. Nil when this Mac has none ready.
    private static func wishReader(_ asked: String) -> AIPick? {
        #if DEBUG
        // "(none)" stands for a Mac with no model at all.
        if let canned = DebugState.mailWishAnswer { return canned == "(none)" ? nil : .apple }
        #endif
        return MailModel.readerOnThisMac(for: asked.count + 1500)
    }

    // MARK: Answering

    /// The last exchange about a conversation, so "and when?" still makes sense.
    private static var last: (key: String, question: String, answer: String, accounts: Set<String>)?

    static func forget() {
        last = nil
        madeFrom = [:]
        inHistory = []
        readInTalk = []
        talk += 1
    }

    /// Counts the talks, so a note about an answer of the last talk is not put on an answer of this one.
    private static var talk = 0

    /// Which accounts' mail each answer in the talk was made from. Text highlighted in such an answer is mail text:
    /// it may go to a model outside this Mac only where those accounts allow it.
    private static var madeFrom: [Int: Set<String>] = [:]
    /// The accounts whose mail the plan being built reads.
    private static var reading: Set<String> = []
    /// The accounts behind the quote that goes with the question being planned.
    private static var quoted: Set<String> = []

    /// The accounts whose mail is in a quote. Empty when it is not mail text.
    /// Accounts whose mail text sits in the talk's own history: it was quoted to a model that was allowed to read it.
    /// The history goes along with every later question, so it follows the same rule as the mail itself.
    private(set) static var inHistory: Set<String> = []

    /// Mail text of these accounts was handed to the model with the talk's history.
    static func joinedHistory(_ accounts: Set<String>) { inHistory.formUnion(accounts) }

    /// Every account whose mail text was put in front of a model in this talk, noted before the answer is written.
    /// An answer nothing else is known about counts as made from all of it.
    private static var readInTalk: Set<String> = []

    /// Notes on the answers written since `before` that they were made from mail of these accounts. A note only
    /// ever adds accounts: an answer is never said to hold less mail than was noted before, or none at all.
    private static func note(_ accounts: Set<String>, since before: Set<Int>, in run: AgentRun, talk mine: Int) {
        guard mine == talk, !accounts.isEmpty else { return }
        for entry in run.entries where !before.contains(entry.id) {
            if case .assistant = entry { madeFrom[entry.id] = (madeFrom[entry.id] ?? []).union(accounts) }
        }
    }

    /// Runs the making of an answer about mail text of these accounts. Whatever the answer says, it was made from that mail.
    static func marking(_ accounts: Set<String>, in run: AgentRun, work: () async throws -> Void) async rethrows {
        let before = Set(run.entries.map(\.id))
        let mine = talk
        readInTalk.formUnion(accounts)
        defer { note(accounts, since: before, in: run, talk: mine) }
        try await work()
    }

    /// The same for answers the chosen model is about to write on its own: each one made from now until the run
    /// rests had this mail text in front of it, in the quote or in the talk's history.
    static func markComing(_ accounts: Set<String>, in run: AgentRun) {
        guard !accounts.isEmpty else { return }
        let before = Set(run.entries.map(\.id))
        let mine = talk
        readInTalk.formUnion(accounts)
        Task { @MainActor in
            while mine == talk, run.state.isActive { try? await Task.sleep(nanoseconds: 300_000_000) }
            note(accounts, since: before, in: run, talk: mine)
        }
    }

    /// The accounts whose mail a highlighted piece of an answer holds. An answer nothing was noted about (it is
    /// still being written, or it came from a turn that was stopped) counts as made from all the mail this talk
    /// has read: when in doubt, the text stays where the mail's own rule keeps it.
    static func accounts(of quote: AgentRun.Quote?) -> Set<String> {
        guard let quote, quote.fromAssistant else { return [] }
        return madeFrom[quote.source] ?? inHistory.union(readInTalk)
    }

    private typealias Update = @MainActor (String) -> Void

    private struct Plan {
        var notice: String?
        var activity = "Thinking on this Mac"
        var work: @MainActor (AgentRun, @escaping Update) async throws -> Void
    }

    /// Takes a message typed in the Assistant while Mail is on screen.
    ///
    /// Kea's own buttons say what they want by themselves. Any other message is read by a model on this Mac first.
    /// The message shows in the talk at once, and whoever answers takes the turn up from there.
    /// - Parameter hasKey: another model is set up that can do jobs on the web. A message goes on to it, through
    ///   `elsewhere`, only after a model on this Mac read it as not about mail. That other model may be outside
    ///   this Mac and can look into mail with its tools, so a message nobody here could read never goes to it.
    ///   With no such model, and while a mail is being written, every message is one for Mail.
    /// - Parameter elsewhere: sends the message on. It is handed the turn that was started for it.
    static func send(_ text: String, quote: AgentRun.Quote? = nil, run: AgentRun, hasKey: Bool = false,
                     elsewhere: @escaping @MainActor (_ begun: Int?) -> Void = { _ in }) {
        let asked = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let scene = scene
        let typedAt = place
        var mayLeave = hasKey
        if case .writing = scene { mayLeave = false }
        // Known without reading: a question about words highlighted in this talk that has nowhere else to go, and
        // Kea's own buttons.
        if quote != nil, !mayLeave {
            start(text, quote: quote, run: run) { plan(for: asked, scene: scene, wish: MailWishRead(kind(scene).usual), quote: quote) }
            return
        }
        if quote == nil, isButton(asked, scene) {
            start(text, quote: nil, run: run) { button(asked, scene) ?? fixed("") }
            return
        }
        // A model on this Mac reads what the message wants.
        guard let reader = wishReader(asked) else {
            // Nobody here can read it, so it may well be about mail: it stays with Mail's helper, which sends mail
            // text out only for the accounts that allow it. It is not handed to the model that does jobs.
            start(text, quote: quote, run: run) { plan(for: asked, scene: scene, wish: MailWishRead(kind(scene).usual), quote: quote) }
            return
        }
        guard let begun = run.begin(text, quote: quote, activity: "Reading what you asked") else { return }
        Task { @MainActor [weak run] in
            let read = await wish(asked, scene: kind(scene), reader: reader)
            guard let run else { return }
            // Paused while the message was read: nobody would take the turn up after the pause, so it ends here.
            if run.isHeld(begun) { run.stop() }
            // Stopped, or the talk was cleared, while the message was read.
            guard run.isWaiting(begun) else { return }
            if mayLeave, read?.wish == .other {
                elsewhere(begun)
                return
            }
            // Not about mail, and no one else to hand it to: Mail's helper does what it can with it.
            let wish = read.flatMap { $0.wish == .other ? nil : $0 } ?? MailWishRead(kind(scene).usual)
            // The message was about the mail on screen, and another one is on screen now: nothing is done to it.
            let aboutScreen = quote != nil || (wish.wish != .catchUp && wish.wish != .allMail)
            if aboutScreen, typedAt != place {
                start(text, quote: quote, run: run, taking: begun) { fixed("You moved to another mail while Kea read your message, so nothing was done. Send it again here.") }
                return
            }
            start(text, quote: quote, run: run, taking: begun) { plan(for: asked, scene: scene, wish: wish, quote: quote) }
        }
    }

    /// Builds the plan and starts its turn. Which accounts' mail the plan reads is noted while it is built.
    private static func start(_ text: String, quote: AgentRun.Quote?, run: AgentRun, taking begun: Int? = nil, _ build: () -> Plan) {
        reading = []
        quoted = accounts(of: quote)
        let plan = build()
        let accounts = reading
        quoted = []
        run.sendLocal(text, quote: quote, notice: plan.notice, activity: plan.activity, taking: begun) { [weak run] _, update in
            guard let run else { return }
            try await marking(accounts, in: run) { try await plan.work(run, update) }
        }
    }

    /// True for the words of one of Kea's own buttons, where that button is shown.
    private static func isButton(_ asked: String, _ scene: Scene) -> Bool {
        if [catchUp, waiting, receipts].contains(asked) { return true }
        switch scene {
        case .writing: return [write, shorter, friendlier].contains(asked)
        case .reading: return [sumUp, toDo, draft].contains(asked)
        case .lists: return false
        }
    }

    /// What one of Kea's own buttons does. The words are Kea's, so there is nothing to read.
    private static func button(_ asked: String, _ scene: Scene) -> Plan? {
        switch asked {
        case catchUp: return answering(MailSmart.catchUpJob())
        case waiting: return answering(MailSmart.waitingJob())
        case receipts: return answering(MailSmart.receiptsJob())
        default: break
        }
        switch scene {
        case .writing(let composer):
            switch asked {
            case write: return writing(composer, twist: "")
            case shorter: return writing(composer, twist: "Make it shorter: fewer words, the same points.")
            case friendlier: return writing(composer, twist: "Make it friendlier and warmer, without changing what it says.")
            default: return nil
            }
        case .reading(let rows):
            switch asked {
            case sumUp, toDo: return asking(asked, about: rows)
            case draft: return drafting(notes: "")
            default: return nil
            }
        case .lists:
            return nil
        }
    }

    /// What to do with a typed message, once it is known what it wants.
    private static func plan(for asked: String, scene: Scene, wish: MailWishRead, quote: AgentRun.Quote? = nil) -> Plan {
        // A question about something said earlier in this talk: it is answered from that text, with the mail on screen beside it.
        if let quote {
            let rows: [MailRow] = switch scene {
            case .reading(let rows): rows
            case .writing, .lists: mail.messages
            }
            return asking(asked, about: rows, quote: quote)
        }
        // Some questions are about all your mail, whatever is open.
        switch wish.wish {
        case .catchUp: return answering(MailSmart.catchUpJob())
        case .allMail: return askingAllMail(asked)
        default: break
        }
        switch scene {
        case .writing(let composer):
            // A question while you write is about the mail you answer; anything else says how to change the draft.
            if wish.wish == .thisMail { return mail.messages.isEmpty ? askingAllMail(asked) : asking(asked, about: mail.messages) }
            return writing(composer, twist: asked)
        case .reading(let rows):
            if wish.wish == .reply { return drafting(notes: wish.say) }
            return asking(asked, about: rows)
        case .lists:
            return askingAllMail(asked)
        }
    }

    /// A question over all your mail. A model on this Mac reads it first (who, when, what), then the saved mail
    /// finds what fits. Whose mail the answer is made from, and who may read it, is known only then.
    private static func askingAllMail(_ asked: String) -> Plan {
        Plan(notice: nil, activity: "Reading your question on this Mac") { run, update in
            let read = await MailSmart.readQuestion(asked)
            // Stopped while the question was read: no mail is looked up, and none is handed to a model.
            try Task.checkCancellation()
            reading = []
            quoted = []
            let plan = answering(MailSmart.askMailJob(asked, plan: read))
            let accounts = reading
            run.setActivity(plan.activity)
            try await marking(accounts, in: run) { try await plan.work(run, update) }
            if let notice = plan.notice { run.addNotice(notice) }
        }
    }

    private static func fixed(_ text: String) -> Plan {
        Plan(notice: nil) { _, update in update(text) }
    }

    /// Who may read mail of these accounts for the Assistant. "Always Claude" in the Assistant's settings counts here
    /// too, but only where a model outside this Mac was turned on for the account.
    private static func maker(accounts: Set<String>, length: Int) -> MailSmart.Maker? {
        // Mail text in a quote counts like mail in the prompt: its accounts have a say too.
        let accounts = accounts.union(quoted)
        reading.formUnion(accounts)
        let pick = MailSmart.maker(.ask, accounts: accounts, length: length)
        if pick == .mac, app.settings.answerWith == "claude", app.hasAPIKey, MailSmart.outsideAllowed(accounts) {
            return MailSmart.Maker(pick: AIPick(provider: AIKind.claude.rawValue, kind: .claude, model: AIPlanner.claudeMiddle, outside: true))
        }
        return pick
    }

    private static func notice(_ maker: MailSmart.Maker) -> String {
        if maker.isMac { return "Answered on this Mac by Apple's model." }
        return maker.here ? "Answered on this Mac by your local model." : "Answered by \(maker.pick.kind.short), which you turned on for this account."
    }

    private static func make(_ prompt: String, instructions: String, maker: MailSmart.Maker, update: @escaping Update) async throws -> String {
        if maker.isMac {
            return try await app.onDevice.write(String(prompt.prefix(MailSmart.macRoom + 1500)), instructions: instructions + MailSmart.guardLine, update: update)
        }
        return try await MailSmart.run(prompt, instructions: instructions + MailSmart.guardLine, maker: maker)
    }

    /// A question about the conversation on screen.
    private static func asking(_ question: String, about rows: [MailRow], quote: AgentRun.Quote? = nil) -> Plan {
        let whole = MailSmart.text(of: rows, room: 40_000)
        let key = MailSmart.key(rows) ?? ""
        // What was said just before goes along for the same conversation. It may have been made from other mail too
        // (a quote from another account's answer), so that mail's accounts have a say in who reads this prompt.
        let before = quote == nil && last?.key == key ? last : nil
        let from = Set(rows.map(\.account)).union(before?.accounts ?? [])
        guard let maker = maker(accounts: from, length: whole.count) else { return fixed(MailSmart.whyNot) }
        // All the mail this answer is made from: the conversation, what was said before, and what is quoted now.
        let all = from.union(quoted)
        // The small model on this Mac reads little: a quote takes its room from the conversation.
        let pointed = quote.map { $0.forModel(room: 700) } ?? ""
        var prompt = rows.isEmpty ? "" : "Subject: \(rows.first?.subject ?? "")\n\nThe conversation:\n\n"
            + (maker == .mac ? MailSmart.text(of: rows, room: MailSmart.macRoom - 1100 - pointed.count) : whole)
        if let before {
            prompt += "\n\nEarlier the user asked: \(before.question)\nYou answered: \(String(before.answer.prefix(500)))"
        }
        if !pointed.isEmpty { prompt += "\n\n" + pointed }
        prompt += "\n\nNow the user asks: " + question
        let instructions = quote == nil
            ? "You help the user with a mail conversation they have open. Answer what they ask, using only what the mails say. Plain, simple English, and short: a few sentences or a short list. Speak to the user as “you”. If the mails do not say, say so."
            : "You help the user with their mail. They point at a part of what was said in this talk, and ask about it. Answer from that part and from the mails given. When they ask you to explain, reword or translate it, do that. Plain, simple English, and short: a few sentences or a short list. Speak to the user as “you”. Do not make up facts about the mail."
        return Plan(notice: notice(maker), activity: maker.here ? "Reading the conversation on this Mac" : "Asking \(maker.pick.kind.short)") { _, update in
            let made = try await make(prompt, instructions: instructions, maker: maker, update: update)
            update(made)
            last = (key, question, made, all)
        }
    }

    /// A question over many mails. The mails are shown as rows to click, each with what the answer says about it:
    /// nobody should have to match numbers in brackets to a list of links.
    private static func answering(_ job: MailSmart.Job) -> Plan {
        if let text = job.fixed { return fixed(text) }
        guard let maker = maker(accounts: job.accounts, length: job.prompt.count) else { return fixed(MailSmart.whyNot) }
        return Plan(notice: notice(maker), activity: maker.here ? "Reading your mail on this Mac" : "Asking \(maker.pick.kind.short)") { run, update in
            let made = try await MailSmart.run(job.prompt, instructions: job.instructions + MailSmart.guardLine, maker: maker)
            let lines = MailAnswerLines.parse(made, count: job.sources.count)
            @MainActor func row(_ number: Int) -> AgentRun.Pick? {
                guard job.sources.indices.contains(number - 1) else { return nil }
                return pick(job.sources[number - 1], note: lines.note(number) ?? "")
            }
            switch job.shape {
            case .perMail:
                // Every mail gets its row, with or without a word from the model.
                update(job.lead)
                var rows: [AgentRun.Pick] = []
                for index in job.sources.indices { if let made = row(index + 1) { rows.append(made) } }
                run.showPicks(rows)
            case .digest:
                var needs: [AgentRun.Pick] = []
                for note in lines.notes { if let made = row(note.number) { needs.append(made) } }
                if needs.isEmpty {
                    update(job.lead + (lines.plain.isEmpty ? "" : "\n\n" + lines.plain))
                } else {
                    update(job.lead + " These look like they need you:")
                    run.showPicks(needs)
                    run.addText(lines.rest)
                }
            case .answer:
                update(lines.plain.isEmpty ? made : lines.plain)
                // The mails the answer names; when it names none, the ones it was given.
                var named: [AgentRun.Pick] = []
                for source in MailSmart.used(lines, text: lines.plain.isEmpty ? made : lines.plain, sources: job.sources) { named.append(pick(source, note: "")) }
                if named.isEmpty { for source in job.sources { named.append(pick(source, note: "")) } }
                run.showPicks(named, title: named.count == 1 ? "From this mail" : "From these mails")
            }
        }
    }

    /// A mail as a row in the chat: who, what the answer says about it, its subject, when. A click opens it.
    private static func pick(_ row: MailRow, note: String) -> AgentRun.Pick {
        let who = row.mine ? "You" : row.from.shown
        // "Lucia Ferreira (via CodeHarbor)" may be named whole, as "Lucia Ferreira" or as "Lucia".
        let bare = who.components(separatedBy: " (").first ?? who
        let first = who.components(separatedBy: " ").first ?? ""
        return AgentRun.Pick(id: "\(row.id)", title: who, note: MailAnswerLines.withoutName(note, names: [who, bare, first]),
                             detail: row.subject.isEmpty ? "(no subject)" : row.subject, side: MailFormat.short(row.date),
                             url: "\(linkScheme)://open/\(row.id)")
    }

    /// Opens an answer to the conversation on screen and writes it, from your words if you gave any.
    private static func drafting(notes: String) -> Plan {
        guard let target = MailActions.target() else { return fixed("There is no mail here to answer.") }
        return Plan(notice: nil, activity: "Writing a reply") { _, update in
            MailActions.reply(all: false, to: target, text: notes)
            guard let composer = mail.composer else {
                update("Kea could not start a reply to this mail.")
                return
            }
            await written(composer, twist: "", done: "A draft is in the reply. Read it before you send: nothing goes out until you click Send.", update: update)
        }
    }

    /// Writes out, or changes, the mail in the composer.
    private static func writing(_ composer: MailComposer, twist: String) -> Plan {
        Plan(notice: nil, activity: twist.isEmpty ? "Writing your mail" : "Changing your mail") { _, update in
            await written(composer, twist: twist, done: twist.isEmpty ? "Your mail is written out. Read it before you send." : "Done. The changed mail is in the composer.", update: update)
        }
    }

    private static func written(_ composer: MailComposer, twist: String, done: String, update: @escaping Update) async {
        let before = composer.text
        if let problem = MailSmart.writeForMe(composer, twist: twist, quiet: true) {
            update(problem)
            return
        }
        while composer.writing, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(120)) }
        update(composer.text == before ? "Kea could not write it this time. Try again, or write it yourself." : done)
    }

    // MARK: Opening a mail from the chat

    static let linkScheme = "kea-mail"

    /// A click on a mail's row. False for any other link.
    static func open(_ url: URL) -> Bool {
        guard url.scheme == linkScheme, let id = Int64(url.lastPathComponent) else { return false }
        mail.show(id)
        return true
    }
}
