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

    // MARK: Who gets a message

    /// Whether a message typed in the Assistant is one for Mail. With a Claude key, a job to do on web pages still goes to Claude.
    static func takes(_ text: String, hasKey: Bool) -> Bool {
        guard on else { return false }
        if !hasKey { return true }
        if case .writing = scene { return true }
        let asked = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ([sumUp, toDo, draft, catchUp, waiting, receipts] as [String]).contains(asked) || draftNotes(asked) != nil
            || wantsCatchUp(asked) || OnDeviceModel.isQuestion(asked) || MailSmart.isQuestion(asked)
    }

    private static func wantsCatchUp(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["catch me up", "catch up", "what's new", "what is new", "whats new"].contains { t.contains($0) }
    }

    /// "Any mail from Priya about the lease?" asks about all mail, even with one conversation open.
    private static func aboutAllMail(_ text: String) -> Bool {
        let t = " " + text.lowercased() + " "
        return [" my mail", " my inbox", " inbox ", " all mail", " any mail", " my emails", " any email", " mail from ", " mails from ", " email from ", " emails from "].contains { t.contains($0) }
    }

    /// "Draft a reply saying I can come on Friday" → "I can come on Friday". Nil when no reply is asked for.
    private static func draftNotes(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let low = t.lowercased()
        let starts = ["draft a reply", "draft a response", "draft an answer", "draft reply", "write a reply", "write a response", "write an answer",
                      "write back", "reply", "answer them", "answer this", "answer that", "answer with", "answer saying", "say yes", "say no"]
        guard let start = starts.first(where: { low.hasPrefix($0) }) else { return nil }
        // "Say yes" and "say no" are themselves what to say.
        if start.hasPrefix("say ") { return t }
        var rest = String(t.dropFirst(start.count)).trimmingCharacters(in: CharacterSet(charactersIn: " :,.-–—"))
        // "Reply" must be the whole word: "replying to this is hard" is no order.
        if let first = String(t.dropFirst(start.count)).unicodeScalars.first, CharacterSet.letters.contains(first) { return nil }
        for lead in ["saying that ", "saying ", "to say that ", "to say ", "that says ", "that ", "with "] where rest.lowercased().hasPrefix(lead) {
            rest = String(rest.dropFirst(lead.count))
            break
        }
        return rest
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

    static func send(_ text: String, quote: AgentRun.Quote? = nil, run: AgentRun) {
        reading = []
        quoted = accounts(of: quote)
        let plan = plan(for: text.trimmingCharacters(in: .whitespacesAndNewlines), quote: quote)
        let accounts = reading
        quoted = []
        run.sendLocal(text, quote: quote, notice: plan.notice, activity: plan.activity) { [weak run] _, update in
            guard let run else { return }
            try await marking(accounts, in: run) { try await plan.work(run, update) }
        }
    }

    private static func plan(for asked: String, quote: AgentRun.Quote? = nil) -> Plan {
        // A question about something said earlier in this talk: it is answered from that text, with the mail on screen beside it.
        if let quote {
            let rows: [MailRow] = switch scene {
            case .reading(let rows): rows
            case .writing, .lists: mail.messages
            }
            return asking(asked, about: rows, quote: quote)
        }
        // Some questions are about all your mail, whatever is open.
        switch asked {
        case catchUp: return answering(MailSmart.catchUpJob())
        case waiting: return answering(MailSmart.waitingJob())
        case receipts: return answering(MailSmart.receiptsJob())
        default:
            if wantsCatchUp(asked) { return answering(MailSmart.catchUpJob()) }
            if aboutAllMail(asked) { return answering(MailSmart.askMailJob(asked)) }
        }
        switch scene {
        case .writing(let composer):
            // A question while you write is about the mail you answer; anything else says how to change the draft.
            if asked != write, asked != shorter, asked != friendlier, OnDeviceModel.isQuestion(asked) || MailSmart.isQuestion(asked) {
                return mail.messages.isEmpty ? answering(MailSmart.askMailJob(asked)) : asking(asked, about: mail.messages)
            }
            switch asked {
            case write: return writing(composer, twist: "")
            case shorter: return writing(composer, twist: "Make it shorter: fewer words, the same points.")
            case friendlier: return writing(composer, twist: "Make it friendlier and warmer, without changing what it says.")
            default: return writing(composer, twist: asked)
            }
        case .reading(let rows):
            if let notes = draftNotes(asked) { return drafting(notes: notes) }
            return asking(asked, about: rows)
        case .lists:
            return answering(MailSmart.askMailJob(asked))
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
