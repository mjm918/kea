import Foundation

/// What the app knows about an element before an agent acts on it.
public struct ElementFacts: Equatable, Sendable {
    public var role: String
    public var name: String
    public var tag: String
    /// The `type` of an input or button.
    public var type: String
    public var autocomplete: String
    public var href: String
    /// Text on the button that would send the form this element sits in.
    public var formSubmitName: String
    public var formHasPassword: Bool
    public var formHasPayment: Bool
    public var formIsSearch: Bool
    /// True when a click on this element sends its form.
    public var submitsForm: Bool
    /// The page says text can be put in it.
    public var editable: Bool

    public init(role: String = "", name: String = "", tag: String = "", type: String = "", autocomplete: String = "",
                href: String = "", formSubmitName: String = "", formHasPassword: Bool = false,
                formHasPayment: Bool = false, formIsSearch: Bool = false, submitsForm: Bool = false, editable: Bool = false) {
        self.role = role; self.name = name; self.tag = tag; self.type = type; self.autocomplete = autocomplete
        self.href = href; self.formSubmitName = formSubmitName; self.formHasPassword = formHasPassword
        self.formHasPayment = formHasPayment; self.formIsSearch = formIsSearch; self.submitsForm = submitsForm
        self.editable = editable
    }

    public init(json: JSONValue) {
        self.init(role: json["role"]?.stringValue ?? "", name: json["name"]?.stringValue ?? "",
                  tag: json["tag"]?.stringValue ?? "", type: json["type"]?.stringValue ?? "",
                  autocomplete: json["autocomplete"]?.stringValue ?? "", href: json["href"]?.stringValue ?? "",
                  formSubmitName: json["formSubmitName"]?.stringValue ?? "",
                  formHasPassword: json["formHasPassword"]?.boolValue ?? false,
                  formHasPayment: json["formHasPayment"]?.boolValue ?? false,
                  formIsSearch: json["formIsSearch"]?.boolValue ?? false,
                  submitsForm: json["submitsForm"]?.boolValue ?? false,
                  editable: json["editable"]?.boolValue ?? false)
    }

    /// Words can be typed into it. To type into a thing it is clicked first, so what is no field is never typed into:
    /// that click would press it.
    public var takesText: Bool {
        switch tag {
        case "input": !["button", "submit", "reset", "image", "checkbox", "radio", "file", "range", "color", "hidden"].contains(type.lowercased())
        case "textarea": true
        case "button", "select", "a", "summary", "label", "option": false
        // Whatever lies in an editable part counts as editable too, a button in there as well.
        default: editable && ["", "textbox", "searchbox", "combobox"].contains(role.lowercased())
        }
    }

    /// Something inside an editable part, not that part itself. It may be a button that does not say so.
    var isInsideEditable: Bool { takesText && role.isEmpty && !["input", "textarea"].contains(tag) }

    /// Enter or space on it is a click on it.
    /// Any part of a page can be made into a button, so everything that has the keyboard and is no text field counts.
    var isPressedByKeys: Bool { !takesText && !showsAnotherPage && !["select", "body", "html", ""].contains(tag) }

    /// It can show a page of another site, which Kea cannot look into.
    var showsAnotherPage: Bool { ["iframe", "frame", "object", "embed"].contains(tag) }

    /// Password, one-time code and card fields. Agents never type into these and never read them.
    public var isSecretField: Bool {
        let t = type.lowercased(), ac = autocomplete.lowercased()
        if t == "password" { return true }
        return ac.contains("password") || ac.contains("one-time-code") || ac.hasPrefix("cc-")
    }
}

public enum AgentAction: Equatable, Sendable {
    case click
    case type(submit: Bool)
    case pressEnter
    case pressSpace
    case select
}

public enum Risk: Equatable, Sendable {
    case none
    /// The step waits for the user. The text says why, in plain words.
    case needsUser(String)
    /// The step is never done by an agent. The user does it.
    case userOnly(String)
}

/// Decides which steps an agent may take alone and which wait for the user.
/// This runs in the app, outside the model, so a page cannot talk its way past it.
public enum RiskRules {
    static let money = ["buy", "purchase", "pay", "checkout", "check out", "place order", "order now", "complete order",
                        "subscribe", "donate", "bid", "transfer", "withdraw", "send money", "confirm and pay", "upgrade", "book now", "reserve"]
    static let publish = ["send", "post", "publish", "tweet", "share", "reply", "comment", "submit", "apply", "invite", "email"]
    static let destroy = ["delete", "remove", "erase", "clear", "discard", "cancel subscription", "close account",
                          "deactivate", "unsubscribe", "reset", "revoke", "sign out", "log out"]
    static let account = ["sign up", "create account", "register", "authorize", "authorise", "allow", "grant", "accept",
                          "agree", "confirm", "install", "connect", "save changes", "change password"]

    static func matches(_ text: String, _ words: [String]) -> String? {
        let t = " " + text.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression) + " "
        return words.first { t.contains(" " + $0 + " ") }
    }

    static func reason(for label: String) -> String? {
        if matches(label, money) != nil { return "This may spend money." }
        if matches(label, destroy) != nil { return "This may delete or undo something." }
        if matches(label, publish) != nil { return "This sends or posts something others can see." }
        if matches(label, account) != nil { return "This changes an account or gives a permission." }
        return nil
    }

    public static func assess(_ action: AgentAction, on element: ElementFacts) -> Risk {
        if element.isSecretField {
            switch action {
            case .type, .pressEnter, .pressSpace: return .userOnly("Passwords, codes and card numbers are typed by you, not by an agent.")
            case .click, .select: break
            }
        }
        let label = element.name
        if action == .pressEnter || action == .pressSpace {
            if element.isPressedByKeys { return assess(.click, on: element) }
            if element.showsAnotherPage {
                return .needsUser("This part of the page is from another site. Kea cannot see what the key does there.")
            }
        }
        // To type into a thing it is clicked first, and Enter or Space may press it.
        if action != .click, action != .select, element.isInsideEditable {
            let press = assess(.click, on: element)
            if press != .none { return press }
        }
        switch action {
        case .click:
            if element.submitsForm {
                if element.formHasPassword { return .needsUser("This sends a sign-in form.") }
                if element.formHasPayment { return .needsUser("This sends payment details.") }
                if element.formIsSearch, reason(for: label) == nil || matches(label, ["search", "find", "go"]) != nil { return .none }
            }
            if let why = reason(for: label) {
                // A search box's "Submit" is not risky.
                if element.formIsSearch, matches(label, publish) != nil, matches(label, money + destroy + account) == nil { return .none }
                return .needsUser(why)
            }
            return .none

        case .pressEnter, .type(submit: true):
            // Enter in a form field sends the form: judge it like the form's own button.
            if element.formIsSearch { return .none }
            if element.formHasPassword { return .needsUser("This sends a sign-in form.") }
            if element.formHasPayment { return .needsUser("This sends payment details.") }
            if !element.formSubmitName.isEmpty, let why = reason(for: element.formSubmitName) { return .needsUser(why) }
            return .none

        case .type(submit: false), .select, .pressSpace:
            return .none
        }
    }
}

// MARK: - "Are you human?" checks

public struct PageFacts: Equatable, Sendable {
    public var title: String
    public var bodyText: String
    /// Addresses of frames on the page that are big enough to be seen.
    public var visibleFrames: [String]
    /// True when the page has one of the known check widgets on it (by its markup).
    public var hasCheckWidget: Bool

    public init(title: String = "", bodyText: String = "", visibleFrames: [String] = [], hasCheckWidget: Bool = false) {
        self.title = title; self.bodyText = bodyText; self.visibleFrames = visibleFrames; self.hasCheckWidget = hasCheckWidget
    }
}

public enum BotCheck: Equatable, Sendable {
    case none
    /// The whole page is a check. Nothing else can be done until it is passed.
    case wall(String)
    /// The page works, but a check sits in it (often next to a form button).
    case widget(String)

    public var isPresent: Bool { self != .none }
}

/// Spots pages that ask the visitor to prove they are a person.
/// Kea does not answer these. It pauses the agent and hands the page to the user.
public enum BotCheckDetector {
    static let wallTitles = ["just a moment", "attention required", "verify you are human", "are you a robot",
                             "security check", "pardon our interruption", "human verification", "access denied",
                             "robot check", "bot verification", "checking your browser", "one more step", "please verify"]
    static let wallPhrases = ["verify you are human", "verifying you are human", "checking if the site connection is secure",
                              "confirm you are not a robot", "confirm you're not a robot", "are you a robot",
                              "unusual traffic", "press and hold", "press & hold", "complete the security check",
                              "enable javascript and cookies to continue", "prove you are human", "automated access"]
    static let frameHosts: [(String, String)] = [
        ("challenges.cloudflare.com", "Cloudflare"), ("hcaptcha.com", "hCaptcha"), ("google.com/recaptcha", "reCAPTCHA"),
        ("recaptcha.net", "reCAPTCHA"), ("arkoselabs.com", "Arkose"), ("funcaptcha.com", "Arkose"),
        ("captcha-delivery.com", "DataDome"), ("perimeterx", "PerimeterX"), ("px-cdn.net", "PerimeterX"),
    ]

    public static func detect(_ page: PageFacts) -> BotCheck {
        let title = page.title.lowercased()
        let body = page.bodyText.lowercased()
        let short = page.bodyText.count < 1500
        let frameVendor = page.visibleFrames.lazy.compactMap { src -> String? in
            let s = src.lowercased()
            return frameHosts.first { s.contains($0.0) }?.1
        }.first

        if short, wallTitles.contains(where: { title.contains($0) }) {
            return .wall(frameVendor ?? "this site")
        }
        if short, wallPhrases.contains(where: { body.contains($0) }) {
            return .wall(frameVendor ?? "this site")
        }
        if let frameVendor { return short ? .wall(frameVendor) : .widget(frameVendor) }
        if page.hasCheckWidget { return .widget("this site") }
        return .none
    }
}
