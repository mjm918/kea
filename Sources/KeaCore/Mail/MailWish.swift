import Foundation

/// What a message typed to Mail's helper asks for.
public enum MailWish: String, Sendable, CaseIterable {
    /// To hear what is new or unread.
    case catchUp = "catch_up"
    /// A question about mail as a whole, or about mail that is not on screen.
    case allMail = "all_mail"
    /// A question about the conversation on screen.
    case thisMail = "this_mail"
    /// An answer to the conversation on screen, to be written.
    case reply
    /// A change to the mail that is being written.
    case change
    /// Not about mail at all.
    case other
}

/// A message to Mail's helper, as a model read it.
public struct MailWishRead: Equatable, Sendable {
    public var wish: MailWish
    /// For a reply: what it should say, in the person's own words. Empty when they said nothing about that.
    public var say: String

    public init(_ wish: MailWish, say: String = "") {
        self.wish = wish
        self.say = say
    }
}

/// Reads what a message to Mail's helper wants. Kea keeps no lists of words that ask, order or greet: a model
/// reads the message, and Kea keeps only an answer it can check.
public enum MailWishReader {
    /// What is on screen in Mail when the message is typed. It decides which wishes make sense.
    public enum Scene: String, Sendable {
        /// The lists of mail, with no conversation open.
        case lists
        /// A conversation is open.
        case reading
        /// A mail is being written.
        case writing

        /// The wishes a message can have here.
        public var wishes: [MailWish] {
            switch self {
            case .lists: [.catchUp, .allMail, .other]
            case .reading: [.catchUp, .allMail, .thisMail, .reply, .other]
            case .writing: [.catchUp, .allMail, .thisMail, .change]
            }
        }

        /// What a message is taken as when nobody could read it.
        public var usual: MailWish {
            switch self {
            case .lists: .allMail
            case .reading: .thisMail
            case .writing: .change
            }
        }

        var words: String {
            switch self {
            case .lists: "They are looking at their lists of mail. No conversation is open."
            case .reading: "They have one conversation open and are reading it."
            case .writing: "They are writing a mail."
            }
        }
    }

    private static func meaning(_ wish: MailWish, in scene: Scene) -> String {
        switch wish {
        case .catchUp: "they want to hear what is new or unread in their mail."
        case .allMail: scene == .lists ? "they ask about their mail or the people in it, or want something found in it: what someone wrote, who wrote or waits for them, mail from a sender, mail of some time."
                                       : "they ask about other mail than the conversation on screen, and say which: a sender by name, mail of last week or another time, or their mailbox as a whole."
        case .thisMail: scene == .writing ? "they ask a question about the mail they are answering: what it says or what it wants."
                                          : "they ask about the conversation on screen: what it says, what to do about it, a summary, an explanation, a translation."
        case .reply: "they ask for an answer to this conversation to be written."
        case .change: "they say how the mail they are writing should be written or changed: shorter, warmer, another point added, another language."
        case .other: "it is not about their mail: something to do or to look up on the web."
        }
    }

    private static func example(_ wish: MailWish, in scene: Scene) -> String {
        switch wish {
        case .catchUp: #"Message: anything new since this morning"# + "\n" + #"{"want":"catch_up","say":""}"#
        case .allMail: #"Message: what did northwind say about the price last week"# + "\n" + #"{"want":"all_mail","say":""}"#
        case .thisMail: scene == .writing ? #"Message: when do they need it by?"# + "\n" + #"{"want":"this_mail","say":""}"#
                                          : #"Message: what does she want from me"# + "\n" + #"{"want":"this_mail","say":""}"# + "\n"
                                            + #"Message: how much is it in total?"# + "\n" + #"{"want":"this_mail","say":""}"#
        case .reply: #"Message: tell him thursday at ten works for me"# + "\n" + #"{"want":"reply","say":"thursday at ten works for me"}"#
        case .change: #"Message: more formal, and say sorry for the delay"# + "\n" + #"{"want":"change","say":""}"#
        case .other: #"Message: open the booking site and find a table for two"# + "\n" + #"{"want":"other","say":""}"#
        }
    }

    /// What the model is told. The answer must be JSON and nothing else.
    public static func instructions(_ scene: Scene) -> String {
        let wishes = scene.wishes
        var text = """
        The user of a mail app typed a message to its helper. \(scene.words) Say what the message wants. Answer with JSON only, no other words, in this shape:
        {"want":"","say":""}
        "want" is one of these:

        """
        text += wishes.map { "\"\($0.rawValue)\": \(meaning($0, in: scene))" }.joined(separator: "\n")
        if scene == .reading {
            text += "\nA plain question, like when, where, who, how much or why, that does not name another sender or the whole mailbox is about the conversation on screen: \"this_mail\". So is a question about \"this\", \"it\", \"he\", \"she\" or \"they\"."
        }
        if wishes.contains(.reply) {
            text += "\n\"say\" is filled only for \"reply\": the words of the message that say what the answer should tell, copied just as typed. Empty when the message only asks for an answer and does not say what to tell. Empty for every other \"want\"."
        } else {
            text += "\n\"say\" stays empty."
        }
        text += "\nExamples:\n" + wishes.map { example($0, in: scene) }.joined(separator: "\n")
        return text
    }

    public static func prompt(_ message: String) -> String { "Message: \(message)" }

    /// Reads a model's answer. Nil when it is no usable answer: no JSON, or a wish that makes no sense for what
    /// is on screen. Then the message is taken as what is usual there.
    ///
    /// What the reply should say must be words the person typed. If the model wrote words of its own, the whole
    /// message stands in: better too many of the person's words than the model's.
    public static func read(fromModel answer: String?, typed: String, scene: Scene) -> MailWishRead? {
        guard let answer, answer.utf8.count <= 20_000, let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}"), start < end,
              let object = try? JSONSerialization.jsonObject(with: Data(answer[start...end].utf8)) as? [String: Any],
              let name = (object["want"] as? String)?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
              let wish = MailWish(rawValue: name.replacingOccurrences(of: " ", with: "_")), scene.wishes.contains(wish) else { return nil }
        guard wish == .reply else { return MailWishRead(wish) }
        let say = ((object["say"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !say.isEmpty else { return MailWishRead(.reply) }
        func plain(_ text: String) -> String {
            text.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).joined(separator: " ")
        }
        let typedPlain = " " + plain(typed) + " "
        let sayPlain = plain(say)
        guard !sayPlain.isEmpty, typedPlain.contains(" " + sayPlain + " ") else {
            return MailWishRead(.reply, say: typed.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return MailWishRead(.reply, say: say)
    }
}
