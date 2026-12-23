import Foundation
import FoundationModels
import KeaCore

/// The shape Apple's model answers in when it sorts a mail. A small model keeps to a given shape far better
/// than to lines it has to write out by itself. The reason comes first, so it has looked before it picks.
@Generable
struct MailSortAnswer {
    @Guide(description: "What the mail is about and what its writer wants from the reader, in up to twelve plain words. Name the thing, like: Priya asks you to sign the contract by Thursday.")
    var why: String
    @Guide(description: "The kind of mail.")
    var kind: MailSortAnswerKind
    @Guide(description: "True only when a person asks the reader a question, asks them to do something, or waits for their decision. False when the mail only answers, agrees, informs or thanks, and for everything a machine sent.")
    var reply: Bool
}

@Generable
enum MailSortAnswerKind: String {
    case person, receipt, travel, newsletter, notification, promotion
}

/// The same for a mail the reader sent.
@Generable
struct MailSentAnswer {
    @Guide(description: "What the reader asked the other side for, in up to twelve plain words. Nothing, when they asked for nothing.")
    var why: String
    @Guide(description: "True when the mail asks the other side a question, asks them to do or send something, or needs their decision. False when it only answers, tells, thanks or closes a talk.")
    var wait: Bool
}

/// The shape Apple's model answers in when it reads a search typed in plain words. It never says yes or no to
/// "unread" and the like: it copies the typed words that ask for it, and Kea looks them up in the search.
@Generable
struct MailFindAnswer {
    @Guide(description: "Every person or company the search names as the one who sent, wrote or said something, copied from the search. A name in a search is nearly always the sender. Empty when it names nobody.", .maximumCount(3))
    var from: [String]
    @Guide(description: "Who the mail went to, copied from the search. Empty when it names nobody.", .maximumCount(3))
    var to: [String]
    @Guide(description: "The exact words of the search that name a time, like: last month, this week, since monday. Empty when it names no time.")
    var time: String
    @Guide(description: "The first day of that time, as YYYY-MM-DD. Empty when the search names no time.")
    var after: String
    @Guide(description: "The first day after that time, as YYYY-MM-DD. Empty when the search names no time, or the time has no end.")
    var before: String
    @Guide(description: "The exact word of the search that asks for unread mail. Empty when the search does not ask for unread mail.")
    var unread: String
    @Guide(description: "The exact words of the search that ask for mail with a file attached. Empty when it does not ask for that.")
    var files: String
    @Guide(description: "The exact word of the search that asks for flagged mail. Empty when it does not ask for that.")
    var flagged: String
    @Guide(description: "The exact words of the search that say the person sent the mail themselves, like: I sent. Empty when it does not say so.")
    var mine: String
    @Guide(description: "A group of mail, only when the search asks for that group by its name: person, receipt, travel, newsletter, notification or promotion. Empty otherwise.")
    var kind: String
    @Guide(description: "The exact words of the search that name that group. Empty when kind is empty.")
    var kindWords: String
    @Guide(description: "What is left and says what the mail is about: the words a mail must hold, copied from the search. Never the words that only ask or point, like show, find, what, did, my, me, all, mail, about. Never a name from the from field. Never the words of the time.", .maximumCount(6))
    var words: [String]
}

/// The shape Apple's model answers in when it is asked for other ways to say what a search is about.
@Generable
struct MailAlsoAnswer {
    @Guide(description: "Up to five other words or short phrases a mail about the same thing could use instead: other forms of the word, close words, the usual name of such a mail. Empty when the words are a person's name, a number or a code.", .maximumCount(5))
    var also: [String]
}

/// The model will not read this one mail: its language, its length, or words Apple's model stays away from.
/// The model itself is fine, so the mail keeps the rules' guess and the next mail gets its turn.
struct MailSortRefused: Error {}

extension OnDeviceModel {
    /// Apple's model sorts one mail. What it says comes back as the three lines any other model writes.
    func sortMail(_ prompt: String, instructions: String) async throws -> String {
        let made = try await Self.aboutTheMail {
            try await LanguageModelSession(instructions: instructions).respond(to: String(prompt.prefix(MailSmart.macRoom + 1500)), generating: MailSortAnswer.self).content
        }
        return "why: \(made.why)\nkind: \(made.kind.rawValue)\nreply: \(made.reply ? "yes" : "no")"
    }

    /// Apple's model names other ways to say what a search is about. It is given those words only.
    nonisolated static func alsoWords(_ topic: String, instructions: String) async throws -> String {
        let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 90)
        let made = try await LanguageModelSession(instructions: instructions)
            .respond(to: String(topic.prefix(200)), generating: MailAlsoAnswer.self, options: options).content
        return String(decoding: (try? JSONSerialization.data(withJSONObject: ["also": made.also])) ?? Data(), as: UTF8.self)
    }

    /// Apple's model reads a search typed in plain words. What it says comes back as the JSON any other model writes.
    /// Off the main thread from start to end: you may be typing the next letter.
    nonisolated static func findMail(_ typed: String, instructions: String) async throws -> String {
        // The same words are read the same way each time, and an answer that will not end is cut short: a search
        // must never keep the model from its other work.
        // (Written with `sampling:` because the release is built with the macOS 26 kit, which has no `samplingMode:` yet.)
        let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 260)
        let made = try await LanguageModelSession(instructions: instructions)
            .respond(to: String(typed.prefix(400)), generating: MailFindAnswer.self, options: options).content
        let object: [String: Any] = ["from": made.from, "to": made.to, "words": made.words, "time": made.time, "after": made.after,
                                     "before": made.before, "unread": made.unread, "files": made.files, "flagged": made.flagged, "mine": made.mine,
                                     "kind": made.kind, "kindWords": made.kindWords]
        return String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self)
    }

    /// Apple's model reads a mail the reader sent, and says whether they wait for an answer.
    func sentMail(_ prompt: String, instructions: String) async throws -> String {
        let made = try await Self.aboutTheMail {
            try await LanguageModelSession(instructions: instructions).respond(to: String(prompt.prefix(MailSmart.macRoom + 1500)), generating: MailSentAnswer.self).content
        }
        return "wait: \(made.wait ? "yes" : "no")\nwhy: \(made.why)"
    }

    /// Tells "not this mail" from "the model cannot work now" (busy, still loading, switched off).
    private static func aboutTheMail<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation, .unsupportedLanguageOrLocale, .exceededContextWindowSize, .decodingFailure, .refusal:
                throw MailSortRefused()
            default:
                throw error
            }
        }
    }
}
