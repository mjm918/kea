import Foundation

/// A one-time code found in a mail.
public struct MailCode: Equatable, Sendable {
    /// How sure the rules are.
    public enum Sure: String, Sendable {
        /// The mail names it as the code. Safe to offer for filling in.
        case strong
        /// Likely the code, but the wording is loose. Show it, do not fill it in by itself.
        case weak
    }

    /// The code as the user types it: "481920" for "481 920", "123456" for "G-123456".
    public var code: String
    /// The code as the mail writes it.
    public var shown: String
    public var sure: Sure

    public init(code: String, shown: String, sure: Sure) {
        self.code = code
        self.shown = shown
        self.sure = sure
    }
}

/// The main sign-in or verify link of a "magic link" mail.
public struct MailSignInLink: Equatable, Sendable {
    /// Where it goes. Always https. Never cleaned or changed: it carries the sign-in token.
    public var url: URL
    /// The words on the button, like "Sign in to Fernhill".
    public var label: String

    public init(url: URL, label: String) {
        self.url = url
        self.label = label
    }
}

/// Finds one-time codes and sign-in links. Plain rules, no AI: a wrong find is worse than none, so loose cases give nil.
public enum MailSigns: Sendable {
    // MARK: One-time codes

    /// The one-time code of a sign-in or verification mail, or nil.
    ///
    /// A number counts only when the mail names it as a code: a code word right before it ("Your verification
    /// code is 482913"), right after it ("482913 is your code"), or the number alone on a line under such a word.
    /// Years, dates, prices, phone numbers, order numbers and numbers inside links are never taken.
    public static func code(in facts: MailFacts) -> MailCode? {
        let subject = String(MailText.tidy(facts.subject).prefix(500))
        var bodies: [String] = []
        let text = MailText.tidy(facts.text)
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { bodies.append(String(text.prefix(20_000))) }
        if !facts.html.isEmpty {
            let fromHTML = String(MailHTML.plain(facts.html).prefix(20_000))
            if !fromHTML.isEmpty, !bodies.contains(fromHTML) { bodies.append(fromHTML) }
        }
        let allWords = subject + "\n" + bodies.joined(separator: "\n")
        let subjectTier = bestTier(in: subject)
        // Sign-in mail is not list mail. In a newsletter a bare "code" is a shop code, so only clear phrases count there.
        let listMail = facts.header("List-Unsubscribe") != nil || facts.header("List-Id") != nil

        var weak: MailCode?
        if let found = scan(subject, isSubject: true, subjectTier: subjectTier, allWords: allWords, listMail: listMail) {
            if found.sure == .strong { return found }
            weak = found
        }
        for body in bodies {
            guard let found = scan(body, isSubject: false, subjectTier: subjectTier, allWords: allWords, listMail: listMail) else { continue }
            if found.sure == .strong { return found }
            if weak == nil { weak = found }
        }
        return weak
    }

    private enum Tier {
        case strong, loose
    }

    private struct Candidate {
        var typed: String
        var shown: String
        var start: Int
        var end: Int
        /// Letters are part of what is typed ("X7K9Q2").
        var mixed = false
        /// Reads like a year or a date.
        var dateLike = false
    }

    /// Phrases that name a one-time code beyond doubt.
    private static let strongWords = MailPattern(phrases: [
        "verification code", "verify code", "security code", "one-time code", "one time code", "one-time password",
        "one time password", "one-time passcode", "one time passcode", "one-time pin", "otp", "passcode", "pass code",
        "login code", "log-in code", "log in code", "sign-in code", "sign in code", "signin code",
        "authentication code", "auth code", "authorization code", "authorisation code", "2fa code",
        "two-factor code", "two-step code", "two-factor authentication code", "two-step verification code",
        "verification pin", "security pin", "temporary code", "single-use code", "single use code",
        "código de verificación", "codigo de verificacion", "código de seguridad", "código de acceso",
        "código de verificação", "código de segurança",
        "code de vérification", "code de verification", "code de sécurité", "code de connexion", "code à usage unique",
        "bestätigungscode", "sicherheitscode", "verifizierungscode", "einmalcode", "anmeldecode", "einmalpasswort",
        "codice di verifica", "codice di sicurezza", "codice di accesso",
        "verificatiecode", "beveiligingscode", "inlogcode",
        "kod pengesahan", "kod keselamatan", "kode verifikasi", "kode otp", "kod otp",
        "doğrulama kodu", "güvenlik kodu", "kod weryfikacyjny", "verifieringskod",
        "код подтверждения", "код проверки", "проверочный код", "код безопасности", "одноразовый код",
        "验证码", "驗證碼", "校验码", "动态码", "安全码", "認証コード", "確認コード", "ワンタイムパスワード",
        "인증번호", "인증 번호", "인증코드", "인증 코드", "보안 코드", "رمز التحقق", "सत्यापन कोड",
    ])

    /// Words that may name a one-time code, but also other things. They need more proof around them.
    private static let looseWords = MailPattern(phrases: [
        "confirmation code", "access code", "code", "pin", "código", "codigo", "codice", "kod", "kodu", "kode",
        "код", "コード", "코드",
    ])

    /// Words before "code" that make it some other kind of code.
    private static let otherCode = MailPattern(
        #"(?:promo|promotional|discount|coupon|voucher|referral|gift|zip|postal|post|area|country|booking|tracking|order|product|error|source|status|qr|bar|sort|swift|bank|dress|invite|offer|reservation|rabatt|gutschein|colou?r|html|door|gate|lock|lockbox|wi-?fi|alarm|garage|meeting|conference|dial-in|tax|reference)[\s\-]*$"#)

    private static let prefixed = MailPattern(#"(?<![A-Za-z0-9\-])([A-Z]{1,4})-([0-9]{4,8})(?![A-Za-z0-9])(?!-[0-9])"#, caseBlind: false)
    private static let grouped = MailPattern(
        #"(?<![A-Za-z0-9])[0-9]{3}[ \-][0-9]{3}(?![A-Za-z0-9])|(?<![A-Za-z0-9])[0-9]{4}[ \-][0-9]{4}(?![A-Za-z0-9])"#)
    private static let spaced = MailPattern(#"(?<![A-Za-z0-9])[0-9](?: [0-9]){3,7}(?![A-Za-z0-9])"#)
    private static let digits = MailPattern(#"(?<![A-Za-z0-9])[0-9]{4,8}(?![A-Za-z0-9])"#)
    private static let mixed = MailPattern(
        #"(?<![A-Za-z0-9\-])(?=[A-Z0-9]*[0-9])(?=[A-Z0-9]*[A-Z])[A-Z0-9]{5,8}(?![A-Za-z0-9\-])"#, caseBlind: false)

    private static let badBefore: Set<Character> = ["$", "€", "£", "¥", "₹", "₩", "#", "+", "/", "\\", ".", "@", "_", "&", "?", "%", "~", "-", "\u{E000}"]
    private static let badAfter: Set<Character> = ["-", "/", "_", "=", "@", "%", "°", "#", "\u{E000}"]
    private static let moneyBefore = MailPattern(
        #"(?<![a-z])(?:usd|eur|gbp|myr|sgd|aud|cad|inr|jpy|chf|rm|rs\.?|us\$|total|subtotal|amount|price|balance|paid|fee|tax)\s*(?:is|of)?\s*:?\s*$"#)
    private static let unitAfter = MailPattern(
        #"^\s*(?:usd|eur|gbp|myr|sgd|aud|cad|inr|jpy|chf|€|£|¥|₹|px|pt|kg|km|mb|gb|kb|ms|mah|mm|cm|points?|pts|miles|steps|items?|views|followers|likes|users|people|members|minutes?|mins?|seconds?|secs?|hours?|hrs?|days?|years?|months?|weeks?|calories|kcal|am|pm|times)(?![a-z])"#)
    /// A label right before a number that makes it something else than a code: "Order 48291", "Account number is 48291".
    /// A bare "account is" does not count, so "Your sign-in code for your account is 482913" still works.
    private static let otherLabel = MailPattern(
        #"(?:(?<![a-z])(?:order|invoice|receipt|ref|reference|tracking|account|acct|customer|member|membership|ticket|case|booking|reservation|transaction|txn|policy|claim|serial|sku|item|model|flight|gate|seat|room|suite|apt|unit|ext|extension|version|build|issue|po box|box|zip|postal|postcode|tel|telephone|phone|call|fax|mobile|whatsapp|sms|copyright|since|pedido|bestellung|bestellnummer|commande|pesanan|tempahan|id)|©|\(c\))\s*(?:(?:number|no\.?|num\.?|nr\.?|id|#)\s*(?:is|:|=)?|[=:])?\s*[\(\[#:]*\s*$"#)
    /// "card ending 4242", "•••• 4242": the tail of a longer number.
    private static let tailBefore = MailPattern(#"(?:(?<![a-z])(?:ending(?: in| with)?|ends (?:in|with)|digits(?: are| of)?)|\*{3,}|[•●·x]{2,}|…|\.{3})\s*:?\s*$"#)
    /// "… is 771203", "…: 771203".
    private static let namedBefore = MailPattern(#"(?:(?<![a-z])(?:is|ist|est|es|adalah|ialah)|[=:：])\s*$"#)
    private static let wordRun = MailPattern(#"\p{L}+"#)
    private static let sentenceBreak = MailPattern(#"[.!?。！？](?:\s|$)|\n\s*\n"#)
    private static let phoneBefore = MailPattern(#"(?:[0-9][ \-.]|[0-9]\) ?|\+[0-9 ]*)$"#)
    private static let phoneAfter = MailPattern(#"^(?:[ \-][0-9]|\.[0-9])"#)
    private static let compactDate = MailPattern(#"^(?:(?:19|20)[0-9]{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12][0-9]|3[01])|(?:0[1-9]|[12][0-9]|3[01])(?:0[1-9]|1[0-2])(?:19|20)[0-9]{2})$"#)

    private static let gapBreak = MailPattern(#"[0-9.!?。！？;\x{E000}]"#)
    /// Between a code word and the number there is nothing but "is", a colon or a line break.
    private static let veryTight = MailPattern(#"^[\s:：=\-–—]*(?:(?:is|are|ist|est|es|é|adalah|ialah)(?![a-z]))?[\s:：=\-–—]*$"#)
    /// After the number: "is your …", a dash or a colon.
    private static let leadsOn = MailPattern(#"^\s*(?:(?:is|are|es|est|ist|adalah|ialah)(?![a-z])|[—–\-:,=是为がは])"#)
    private static let verbBefore = MailPattern(
        #"(?<![a-z])(?:enter|use|type|input|using|with|ingresa|introduce|usa|utilisez|saisissez|entrez|eingeben|verwende|masukkan|guna|gunakan|введите|输入|入力)\s*[\-:]?\s*$"#)
    private static let promoNear = MailPattern(
        #"checkout|% off|discount|coupon|promo|voucher|redeem|(?<![a-z])sale(?![a-z])|free shipping|shop now|booking|reservation|flight|itinerary|check-in|(?<![a-z])order(?![a-z])|rabatt|gutschein|descuento|réduction|diskaun"#)
    private static let authWords = MailPattern(
        #"sign[ \-]?in|log[ \-]?in|login|verify|verification|confirm|password|authenticat|two-factor|2fa|security|account|identity|iniciar sesi|connexion|anmeld|akaun|log masuk|登录|登入|ログイン|로그인|вход"#)
    private static let wrappers = CharacterSet(charactersIn: " *_\"'“”‘’()[]<>:：|")

    private static func keywordHits(in text: String) -> [(start: Int, end: Int, tier: Tier)] {
        let strong = strongWords.all(in: text).map { (start: $0.start, end: $0.end, tier: Tier.strong) }
        let whole = text as NSString
        var next = 0
        let loose = looseWords.all(in: text).compactMap { hit -> (start: Int, end: Int, tier: Tier)? in
            // A loose word inside a strong phrase ("code" in "verification code") is not counted twice.
            while next < strong.count, strong[next].end < hit.end { next += 1 }
            if next < strong.count, strong[next].start <= hit.start { return nil }
            if otherCode.has(whole.mailBefore(hit.start, 16)) { return nil }
            return (hit.start, hit.end, Tier.loose)
        }
        return (strong + loose).sorted { $0.start < $1.start }
    }

    private static func bestTier(in text: String) -> Tier? {
        let hits = keywordHits(in: text)
        if hits.contains(where: { $0.tier == .strong }) { return .strong }
        return hits.isEmpty ? nil : .loose
    }

    private static func candidates(in text: String) -> [Candidate] {
        var found: [Candidate] = []
        func free(_ hit: MailHit) -> Bool { !found.contains { $0.start < hit.end && hit.start < $0.end } }

        for hit in prefixed.all(in: text) {
            found.append(Candidate(typed: hit[2], shown: hit[0], start: hit.start, end: hit.end))
        }
        for pattern in [grouped, spaced] {
            for hit in pattern.all(in: text) where free(hit) {
                found.append(Candidate(typed: hit[0].filter(\.isNumber), shown: hit[0], start: hit.start, end: hit.end))
            }
        }
        for hit in digits.all(in: text) where free(hit) {
            let value = hit[0]
            let year = value.count == 4 && (value.hasPrefix("19") || value.hasPrefix("20"))
            found.append(Candidate(typed: value, shown: value, start: hit.start, end: hit.end,
                                   dateLike: year || (value.count == 8 && compactDate.has(value))))
        }
        for hit in mixed.all(in: text) where free(hit) {
            found.append(Candidate(typed: hit[0], shown: hit[0], start: hit.start, end: hit.end, mixed: true))
        }
        return found.sorted { $0.start < $1.start }
    }

    /// False for a number whose own neighbours show it is a price, a date, a phone number or a labelled number.
    private static func plausible(_ candidate: Candidate, in whole: NSString, line: NSRange) -> Bool {
        let before = whole.mailCut(max(line.location, candidate.start - 40), candidate.start)
        let after = whole.mailCut(candidate.end, min(line.location + line.length, candidate.end + 30))
        if let last = before.last, badBefore.contains(last) { return false }
        if let first = after.first {
            if badAfter.contains(first) { return false }
            if ".,:".contains(first), after.dropFirst().first?.isNumber ?? false { return false }
        }
        if phoneBefore.has(before) || phoneAfter.has(after) { return false }
        if moneyBefore.has(before) || unitAfter.has(after) || otherLabel.has(before) || tailBefore.has(before) { return false }
        return true
    }

    private static func scan(_ raw: String, isSubject: Bool, subjectTier: Tier?, allWords: String, listMail: Bool) -> MailCode? {
        guard !raw.isEmpty else { return nil }
        let text = MailText.hideAddresses(raw)
        let whole = text as NSString
        let hits = keywordHits(in: text)
        guard !hits.isEmpty || subjectTier != nil else { return nil }
        // Each number with its line, checked once. A text with hundreds of numbers is a table, not a code mail.
        let all = candidates(in: text).prefix(400).compactMap { candidate -> (candidate: Candidate, line: NSRange)? in
            let line = whole.lineRange(for: NSRange(location: candidate.start, length: candidate.end - candidate.start))
            return plausible(candidate, in: whole, line: line) ? (candidate, line) : nil
        }
        let plainOnes = all.filter { !$0.candidate.dateLike && !$0.candidate.mixed }.count
        var weak: MailCode?

        /// Turns a find into an answer. A loose word needs sign-in words in the mail and no shop or trip words near.
        func settle(_ tier: Tier, _ candidate: Candidate) -> MailCode.Sure? {
            if tier == .strong { return .strong }
            if listMail { return nil }
            let near = whole.mailBefore(candidate.start, 100) + " " + whole.mailAfter(candidate.end, 100)
            if promoNear.has(near) { return nil }
            return authWords.has(allWords) ? .strong : .weak
        }

        for (candidate, line) in all {
            let picky = candidate.dateLike || candidate.mixed
            var sure: MailCode.Sure?

            // 1. A code word right before: "Your verification code is 482913".
            if let hit = hits.last(where: { $0.end <= candidate.start }), candidate.start - hit.end <= (hit.tier == .strong ? 40 : 25) {
                let gap = whole.mailCut(hit.end, candidate.start)
                let lineBreaks = gap.filter { $0 == "\n" }.count
                // A few joining words may stand between ("for Fernhill is"); a longer run is another sentence part.
                let fits = picky ? veryTight.has(gap) && (hit.tier == .strong || !candidate.dateLike)
                    : !gapBreak.has(gap) && lineBreaks <= 2 && wordRun.all(in: gap).count <= 3
                if fits { sure = settle(hit.tier, candidate) }
            }

            // 1b. A strong phrase earlier in the same sentence, and the number named by "is" or a colon:
            // "Your one-time password for card ending 4242 is 771203".
            if sure == nil, !picky, let hit = hits.last(where: { $0.end <= candidate.start }), candidate.start - hit.end <= 80 {
                let gap = whole.mailCut(hit.end, candidate.start)
                if namedBefore.has(gap), !sentenceBreak.has(gap) { sure = settle(hit.tier, candidate) }
            }

            // 2. A code word right after: "482913 is your Fernhill code".
            if sure == nil, !candidate.mixed, let hit = hits.first(where: { $0.start >= candidate.end }), hit.start - candidate.end <= 45 {
                let gap = whole.mailCut(candidate.end, hit.start)
                if leadsOn.has(gap), !gapBreak.has(gap), !gap.contains("\n"), !candidate.dateLike || hit.tier == .strong {
                    sure = settle(hit.tier, candidate)
                }
            }

            // 3. Alone on its line, with a code word on the lines around it or in the subject.
            if sure == nil, !isSubject, whole.substring(with: line).trimmingCharacters(in: wrappers.union(.whitespacesAndNewlines)) == candidate.shown {
                let around = tierAround(line, in: whole, hits: hits)
                if around.blocked {
                    sure = nil
                } else if let tier = around.tier {
                    if !picky || tier == .strong { sure = settle(tier, candidate) }
                } else if !picky, let subjectTier {
                    sure = subjectTier == .strong ? .strong : (settle(.loose, candidate) == nil ? nil : .weak)
                }
            }

            // 4. The subject holds one number and a strong code phrase: "Fernhill security code – 482913".
            if sure == nil, isSubject, !picky, subjectTier == .strong, plainOnes == 1 {
                sure = .strong
            }

            // 5. Loose wording: "enter 482913 on the sign-in page. This code expires soon."
            if sure == nil, !picky, candidate.typed.count >= 6, verbBefore.has(whole.mailCut(max(line.location, candidate.start - 20), candidate.start)),
               let hit = hits.first(where: { abs($0.start - candidate.start) <= 150 }), settle(hit.tier, candidate) != nil {
                sure = .weak
            }

            guard let sure else { continue }
            let found = MailCode(code: candidate.typed, shown: candidate.shown, sure: sure)
            if sure == .strong { return found }
            if weak == nil { weak = found }
        }
        return weak
    }

    /// Looks at the lines around a number that stands alone: which code word is near, and whether the line
    /// just above labels the number as something else ("Order number").
    private static func tierAround(_ line: NSRange, in whole: NSString, hits: [(start: Int, end: Int, tier: Tier)]) -> (tier: Tier?, blocked: Bool) {
        var start = line.location
        var linesSeen = 0
        var blocked = false
        while start > 0, linesSeen < 3, line.location - start < 400 {
            let previous = whole.lineRange(for: NSRange(location: start - 1, length: 0))
            start = previous.location
            let words = whole.substring(with: previous).trimmingCharacters(in: .whitespacesAndNewlines)
            if words.isEmpty { continue }
            if linesSeen == 0, otherLabel.has(words), !hits.contains(where: { $0.start >= previous.location && $0.end <= previous.location + previous.length }) {
                blocked = true
            }
            linesSeen += 1
        }
        var end = line.location + line.length
        linesSeen = 0
        while end < whole.length, linesSeen < 2, end - (line.location + line.length) < 200 {
            let next = whole.lineRange(for: NSRange(location: end, length: 0))
            end = next.location + next.length
            if !whole.substring(with: next).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { linesSeen += 1 }
        }
        let near = hits.filter { $0.start >= start && $0.end <= end }
        let tier: Tier? = near.contains(where: { $0.tier == .strong }) ? .strong : (near.isEmpty ? nil : .loose)
        return (tier, blocked)
    }

    // MARK: Sign-in links

    private static let linkLabel = MailPattern(
        #"^(?:(?:click here to |tap here to |click to |tap to )?(?:sign[ \-]?in|log[ \-]?in|login)|verify(?: (?:your|my))?(?: e-?mail)?(?: address)?|verify (?:your |my )?account|confirm(?: (?:your|my))?(?: e-?mail)?(?: address)?|confirm (?:your |my )?account|activate (?:your |my )?account|anmelden|einloggen|e-?mail(?:-adresse)? bestätigen|se connecter|connexion|confirmer (?:mon|votre) (?:adresse )?e-?mail|iniciar sesi[oó]n|verificar (?:mi |tu )?correo|confirmar (?:mi |tu )?correo|accedi|log masuk|sahkan e-?mel|ログイン|登录|登入|验证邮箱|로그인)(?: (?:to|into|in to|with|bei|à|en) .{1,30}| now| here)?[\s!»›→>]*$"#)
    private static let signSubject = MailPattern(
        #"sign[ \-]?in|log[ \-]?in|login|magic link|verify|verification|confirm your|confirm e-?mail|activate|anmeld|bestätig|connexion|confirme|iniciar sesi|verifica|accedi|log masuk|sahkan|ログイン|登录|登入|验证|로그인"#)
    private static let signBody = MailPattern(
        #"link (?:will )?expires?|expires? in|valid for|(?:didn['’]?t|did not) (?:request|ask|try|make|sign)|ignore this (?:e-?mail|message)|(?:click|tap|use|press|follow) the (?:button|link)|single[ \-]use|one[ \-]time (?:link|use)|magic link|läuft .{0,20}ab|expire dans|caduca|scade"#)
    private static let footerStart = MailPattern(
        #"unsubscribe|©|all rights reserved|this (?:e-?mail|message) was sent to|you(?: are|['’]re) receiving this|you received this"#)
    private static let textCue = MailPattern(
        #"sign[ \-]?in|log[ \-]?in|login|verify your e-?mail|confirm your e-?mail|verify your account|confirm your account|activate your account|magic link"#)

    private static let codeSubject = MailPattern(
        #"(?<![a-z])(?:code|otp|passcode|one[ \-]time|2fa|two[ \-]factor|two[ \-]step|verification|verify|security key|kode|código|codice)(?![a-z])"#)

    /// True when the text talks the way sign-in mail from a machine does: the code or link runs out, is for one
    /// use, or can be ignored when you did not ask for it.
    static func soundsAutomatic(_ words: String) -> Bool { signBody.has(words) }

    /// True when a subject says the mail brings a code.
    static func namesCode(_ subject: String) -> Bool { codeSubject.has(subject) }

    /// The main sign-in or verify link of a "magic link" mail, or nil.
    ///
    /// The link must be https, its text must say what it does ("Sign in", "Log in", "Verify your email",
    /// "Confirm your email"), and the mail must read like a sign-in mail. The main button wins over plain links,
    /// and links in the small print at the bottom never count.
    public static func signInLink(in facts: MailFacts) -> MailSignInLink? {
        let subject = MailText.tidy(facts.subject)
        let listMail = facts.header("List-Unsubscribe") != nil || facts.header("List-Id") != nil
        let subjectFits = signSubject.has(subject)
        if listMail, !subjectFits { return nil }

        if !facts.html.isEmpty {
            let read = MailMarkup.anchors(in: facts.html)
            let shown = MailText.tidy(read.text)
            guard subjectFits || signBody.has(shown) else { return nil }
            var footer = Int.max
            if let hit = footerStart.first(in: shown), let range = Range(hit.range, in: shown) {
                footer = shown.distance(from: shown.startIndex, to: range.lowerBound)
            }
            var best: (link: MailSignInLink, score: Int)?
            for anchor in read.anchors {
                guard anchor.label.count <= 48, linkLabel.has(anchor.label), let url = secure(anchor.href) else { continue }
                let score = (anchor.button ? 4 : 2) - (anchor.place >= footer ? 5 : 0) - (anchor.small ? 3 : 0)
                // Without a sign-in subject only a real button counts: a "Log in" link in a page header is not it.
                if score >= (subjectFits ? 2 : 4), score > (best?.score ?? Int.min) { best = (MailSignInLink(url: url, label: anchor.label), score) }
            }
            if let best { return best.link }
        }

        // Plain text: "Click the link below to sign in:" and then one https address.
        let text = MailText.tidy(facts.text)
        guard !text.isEmpty, subjectFits || signBody.has(text) else { return nil }
        let everyAddress = Set(MailText.addresses(in: text).map(\.text))
        guard everyAddress.count <= 3 else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (index, line) in lines.enumerated() {
            guard let cue = textCue.first(in: line) else { continue }
            let near = lines[index..<min(lines.count, index + 4)].joined(separator: "\n")
            let found = Set(MailText.addresses(in: near).map(\.text))
            guard found.count == 1, let address = found.first, let url = secure(address) else { continue }
            let words = cue[0]
            return MailSignInLink(url: url, label: words.prefix(1).uppercased() + words.dropFirst())
        }
        return nil
    }

    /// An https address with a host, or nil.
    private static func secure(_ text: String) -> URL? {
        let address = MailHTML.tidy(address: text)
        guard MailHTML.scheme(of: address) == "https", let url = URL(string: address), let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}
