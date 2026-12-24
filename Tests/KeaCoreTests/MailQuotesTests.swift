import Foundation
import Testing
@testable import KeaCore

/// A mail that ends with a copy of an earlier mail of its conversation gets that copy folded away, and only then.
struct MailQuotesTests {
    private let mira = MailPerson(name: "Mira Okafor", address: "mira@northwind.example")
    private let first = "Hi all, the contract draft for Harbour Lane is ready. Can everybody check the numbers before Friday?"

    private func earlier(_ text: String? = nil) -> [MailQuoted] { [MailQuoted(text: text ?? first, from: mira)] }

    private func safe(_ html: String, _ earlier: [MailQuoted]) -> MailSafeHTML {
        MailHTML.safe(html, allowRemote: false, earlier: earlier) { _ in nil }
    }

    private var gmail: String {
        "<div dir=\"ltr\">Looks fine to me.</div><br><div class=\"gmail_quote\"><div dir=\"ltr\" class=\"gmail_attr\">On Thu, 24 Dec 2026 at 10:00, Mira Okafor &lt;mira@northwind.example&gt; wrote:<br></div>"
            + "<blockquote class=\"gmail_quote\" style=\"margin:0 0 0 .8ex\"><div>Hi all,</div><div>the contract draft for Harbour Lane is ready. Can everybody check the numbers before Friday?</div></blockquote></div>"
    }

    @Test func aCopyOfAnEarlierMailIsFolded() {
        let made = safe(gmail, earlier())
        #expect(made.folded)
        let fold = made.html.range(of: MailQuotes.fold)
        let quote = made.html.range(of: "<div class=\"gmail_quote\">")
        #expect(fold != nil && quote != nil && fold!.upperBound == quote!.lowerBound)
        #expect(made.html.hasPrefix("<div dir=\"ltr\">Looks fine to me.</div>"))
        #expect(made.html.hasSuffix("</details>"))
    }

    @Test func aQuoteOfMailThatIsNotHereStays() {
        #expect(!safe(gmail, []).folded)
        #expect(!safe(gmail, earlier("Something else entirely was written in this other mail of the conversation.")).folded)
        #expect(safe(gmail, []).html == MailHTML.safe(gmail, allowRemote: false) { _ in nil }.html)
    }

    @Test func aForwardedMailStays() {
        // The same marks as an answer, but the mail it carries is not in the conversation.
        let forward = "<div dir=\"ltr\">FYI, see below.</div><br><div class=\"gmail_quote\"><div class=\"gmail_attr\">---------- Forwarded message ---------<br>From: Dana Whitlow</div>"
            + "<div>The harbour office moves to the second floor in January. Please pack your desk by the 30th.</div></div>"
        #expect(!safe(forward, earlier()).folded)
    }

    @Test func outlooksBlockIsFolded() {
        let outlook = "<html><body><div class=\"WordSection1\"><p class=\"MsoNormal\">Agreed, thanks.</p><div><div style=\"border:none;border-top:solid #E1E1E1 1.0pt;padding:3.0pt 0cm 0cm 0cm\">"
            + "<p class=\"MsoNormal\"><b>From:</b> Mira Okafor &lt;mira@northwind.example&gt;<br><b>Sent:</b> Thursday<br><b>To:</b> Ben; Dana; Carla<br><b>Subject:</b> Contract</p></div></div>"
            + "<p class=\"MsoNormal\">Hi all, the contract draft for Harbour Lane is ready. Can everybody check the numbers before Friday?</p></div></body></html>"
        let made = safe(outlook, earlier())
        #expect(made.folded)
        #expect(made.html.contains("Agreed, thanks.</p><div>" + MailQuotes.fold + "<div style="))
    }

    @Test func applesBoxIsFolded() {
        let apple = "<html><body>Fine with me.<br><blockquote type=\"cite\"><div>On 24 Dec 2026, at 10:00, Mira Okafor &lt;mira@northwind.example&gt; wrote:</div><br>"
            + "<div>Hi all, the contract draft for Harbour Lane is ready. Can everybody check the numbers before Friday?</div></blockquote></body></html>"
        #expect(safe(apple, earlier()).folded)
    }

    @Test func anAnswerWrittenUnderTheQuoteStays() {
        let under = "<div>See my notes below.</div><blockquote type=\"cite\"><div>Hi all, the contract draft for Harbour Lane is ready. Can everybody check the numbers before Friday?</div></blockquote>"
            + "<div>Yes, I checked them all on Tuesday and the totals on page four do not add up. Can we talk tomorrow morning?</div>"
        #expect(!safe(under, earlier()).folded)
    }

    @Test func aMailThatIsOnlyAQuoteStays() {
        let only = "<blockquote type=\"cite\"><div>Hi all, the contract draft for Harbour Lane is ready. Can everybody check the numbers before Friday?</div></blockquote>"
        #expect(!safe(only, earlier()).folded)
    }

    @Test func aShortMailIsFoldedOnlyWithItsSendersName() {
        let short = [MailQuoted(text: "Thanks!", from: mira)]
        let named = "<div>You are welcome.</div><div class=\"gmail_quote\"><div class=\"gmail_attr\">Mira Okafor wrote:</div><blockquote>Thanks!</blockquote></div>"
        let other = "<div>You are welcome.</div><div class=\"gmail_quote\"><div class=\"gmail_attr\">Ben Castell wrote:</div><blockquote>Thanks! And one more thing.</blockquote></div>"
        #expect(safe(named, short).folded)
        #expect(!safe(other, short).folded)
    }

    @Test func plainTextIsFoldedFromTheLineOverTheQuote() {
        let text = "Looks fine to me.\n\nOn Thu, 24 Dec 2026 at 10:00, Mira Okafor <mira@northwind.example> wrote:\n> Hi all, the contract draft for Harbour Lane is ready.\n> Can everybody check the numbers before Friday?\n"
        let page = MailBody.pageFromText(text, earlier: earlier())
        #expect(page.hasPrefix("Looks fine to me.\n" + MailQuotes.fold + "On Thu, 24 Dec 2026"))
        #expect(page.hasSuffix("</blockquote>\n</details>") || page.hasSuffix("</blockquote></details>"))
        // Nothing of the conversation is quoted: the page is what it always was.
        #expect(MailBody.pageFromText(text, earlier: []) == MailBody.pageFromText(text))
        #expect(!MailBody.pageFromText(text, earlier: []).contains("<details"))
    }

    @Test func plainTextWithAnAnswerUnderTheQuoteStays() {
        let text = "On Thursday Mira wrote:\n> Hi all, the contract draft for Harbour Lane is ready.\n> Can everybody check the numbers before Friday?\n\nYes, I checked them all on Tuesday and the totals on page four do not add up at all.\n"
        #expect(!MailBody.pageFromText(text, earlier: earlier()).contains("<details"))
    }

    /// A mail with two questions, for answers written between its quoted lines.
    private let asked = "Hi Ben, can you confirm the delivery date for the order we discussed last week? Also, shall I book the room?"

    @Test func shortAnswersBetweenOrUnderTheQuotedLinesStay() {
        // Two short answers, one between two quote boxes and one under them: the sender's own words.
        let between = "<div>Hi Mira,</div><div class=\"gmail_quote\"><div class=\"gmail_attr\">On Thu, Mira Okafor wrote:</div>"
            + "<blockquote class=\"gmail_quote\">Hi Ben, can you confirm the delivery date for the order we discussed last week?</blockquote><div>Yes, Friday.</div>"
            + "<blockquote class=\"gmail_quote\">Also, shall I book the room?</blockquote><div>No need.</div></div>"
        #expect(!safe(between, earlier(asked)).folded)
        // One short answer under the one quote box.
        let under = "<div>Hi Mira,</div><blockquote type=\"cite\"><div>Hi Ben, can you confirm the delivery date for the order we discussed last week? Also, shall I book the room?</div></blockquote><div>Yes.</div>"
        #expect(!safe(under, earlier(asked)).folded)
        // The same mail with nothing under the box is folded.
        let top = "<div>Hi Mira, yes.</div><blockquote type=\"cite\"><div>Hi Ben, can you confirm the delivery date for the order we discussed last week? Also, shall I book the room?</div></blockquote><div><br></div>"
        #expect(safe(top, earlier(asked)).folded)
    }

    @Test func aSignatureUnderTheQuoteDoesNotStopTheFold() {
        let signed = "<div dir=\"ltr\">Looks fine to me.</div><br><div class=\"gmail_quote\"><div class=\"gmail_attr\">On Thu, Mira Okafor wrote:<br></div>"
            + "<blockquote class=\"gmail_quote\"><div>Hi all, the contract draft for Harbour Lane is ready. Can everybody check the numbers before Friday?</div></blockquote></div>"
            + "<br clear=\"all\"><span class=\"gmail_signature_prefix\">-- </span><br><div dir=\"ltr\" class=\"gmail_signature\"><div>Ben Castell</div><div>Northwind Trading</div></div>"
        #expect(safe(signed, earlier()).folded)
        // Words after the signature are the sender's own again.
        #expect(!safe(signed + "<div>PS: call me.</div>", earlier()).folded)
    }

    @Test func anOutlookAnswerOverAMailWithAQuoteBoxOfItsOwnIsFolded() {
        // Outlook marks no end. The answered mail, the quote box that mail carried and the words under it are all quote.
        let outlook = "<div><p>Agreed, thanks.</p><div id=\"divRplyFwdMsg\"><b>From:</b> Mira Okafor<br><b>Sent:</b> Thursday</div>"
            + "<div>Hi all, the contract draft for Harbour Lane is ready. Can everybody check the numbers before Friday?<blockquote>An older mail.</blockquote>Regards, Mira</div></div>"
        #expect(safe(outlook, earlier()).folded)
    }

    @Test func plainTextWithShortAnswersBetweenTheQuotedLinesStays() {
        let text = "Hi Mira,\n\n> Hi Ben, can you confirm the delivery date for the order we discussed last week?\n\nYes, Friday.\n\n> Also, shall I book the room?\n\nNo need.\n"
        #expect(!MailBody.pageFromText(text, earlier: earlier(asked)).contains("<details"))
        let under = "Hi Mira,\n\n> Hi Ben, can you confirm the delivery date for the order we discussed last week?\n> Also, shall I book the room?\n\nYes.\n"
        #expect(!MailBody.pageFromText(under, earlier: earlier(asked)).contains("<details"))
    }

    @Test func plainTextWithASignatureUnderTheQuoteIsFolded() {
        let text = "Looks fine to me.\n\nOn Thu, 24 Dec 2026 at 10:00, Mira Okafor <mira@northwind.example> wrote:\n> Hi all, the contract draft for Harbour Lane is ready.\n> Can everybody check the numbers before Friday?\n\n-- \nBen Castell\nNorthwind Trading\n"
        #expect(MailBody.pageFromText(text, earlier: earlier()).contains("<details"))
    }

    @Test func theButtonNeedsNoScript() {
        #expect(MailQuotes.fold.hasPrefix("<details"))
        #expect(!MailQuotes.fold.lowercased().contains("script") && !MailQuotes.fold.contains("on"))
    }
}
