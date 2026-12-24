import Foundation
import Testing
@testable import KeaCore

@Suite struct MailRichTextTests {
    typealias Run = MailRichText.Run
    typealias Paragraph = MailRichText.Paragraph

    @Test func plainTextStaysExactlyAsTyped() {
        for text in ["", "Hello", "Hello\n\nBye", "  two spaces first\n\ttab\n", "a & b < c > d \"e\"", "Line\r\nNext", "> quoted\n>\n>> deeper"] {
            let rich = MailRichText(plain: text)
            #expect(rich.isPlain)
            #expect(rich.plain == text.replacingOccurrences(of: "\r\n", with: "\n"), "\(text)")
        }
        #expect(MailRichText(plain: "").isEmpty)
        #expect(!MailRichText(plain: "x").isEmpty)
    }

    @Test func aStyleMakesItAPage() {
        #expect(!MailRichText([Paragraph([Run("Hi", bold: true)])]).isPlain)
        #expect(!MailRichText([Paragraph([Run("Hi", font: "Georgia")])]).isPlain)
        #expect(!MailRichText([Paragraph([Run("Hi")], list: .bullet)]).isPlain)
        #expect(!MailRichText([Paragraph([Run("Hi", link: "https://kea.example")])]).isPlain)
        // What a mail may not carry is not a style.
        #expect(MailRichText([Paragraph([Run("Hi", font: "Comic Sans MS", size: 13, color: "red", link: "javascript:alert(1)")])]).isPlain)
    }

    @Test func runsAreJoinedAndChecked() {
        let rich = MailRichText([Paragraph([Run("a", bold: true), Run(""), Run("b", bold: true), Run("c"), Run("d\ne", size: 200), Run("f", font: "georgia", color: "#AABBCC")])])
        #expect(rich.paragraphs[0].runs == [Run("ab", bold: true), Run("c"), Run("d e", size: 72), Run("f", font: "Georgia", color: "#aabbcc")])
        #expect(MailRichText([]).paragraphs.count == 1)
    }

    @Test func aSizeThatIsNoNumberIsDropped() {
        let page = MailRichText([Paragraph([Run("Big", size: 18)])]).html().replacingOccurrences(of: "font-size:18px", with: "font-size:nanpx")
        #expect(page.contains("font-size:nanpx"))
        if let read = MailRichText(html: page) {
            #expect(read.paragraphs[0].runs.allSatisfy { $0.size == nil })
            #expect(!read.html().contains("nan"))
        }
        #expect(Run("x", size: .nan).checked().size == nil)
    }

    @Test func thePageSaysTheStyles() {
        let rich = MailRichText([
            Paragraph([Run("Hello "), Run("bold", bold: true), Run(" and "), Run("slanted", italic: true), Run(" & "), Run("both", bold: true, italic: true, underline: true, strike: true)]),
            Paragraph([]),
            Paragraph([Run("Big serif", font: "Georgia", size: 18, color: "#d0342c"), Run(" "), Run("Kea", link: "https://kea.example/?a=1&b=2")]),
        ])
        let page = rich.html()
        #expect(page.contains("<div>Hello <b>bold</b> and <i>slanted</i> &amp; <b><i><u><s>both</s></u></i></b></div>"))
        #expect(page.contains("<div><br></div>"))
        #expect(page.contains("<span style=\"font-family:Georgia, 'Times New Roman', serif;font-size:18px;color:#d0342c\">Big serif</span>"))
        #expect(page.contains("<a href=\"https://kea.example/?a=1&amp;b=2\">Kea</a>"))
        #expect(page.hasPrefix("<div style=\"font-family:-apple-system"))
        #expect(MailRichText(html: page) == rich)
    }

    @Test func listsAndQuotes() {
        let rich = MailRichText([
            Paragraph([Run("To buy:")]),
            Paragraph([Run("milk")], list: .bullet),
            Paragraph([Run("bread", bold: true)], list: .bullet),
            Paragraph([Run("first")], list: .number),
            Paragraph([Run("second")], list: .number),
            Paragraph([]),
            Paragraph([Run("On Monday, Ana wrote:")]),
            Paragraph([Run("> Can you come?")]),
            Paragraph([Run(">")]),
            Paragraph([Run(">> Earlier "), Run("words", italic: true)]),
            Paragraph([Run("> Bye")]),
        ])
        let page = rich.html()
        #expect(page.contains("<ul style=\"margin:0;padding-left:1.7em\">\n<li>milk</li>\n<li><b>bread</b></li>\n</ul>\n<ol style=\"margin:0;padding-left:1.7em\">\n<li>first</li>\n<li>second</li>\n</ol>"))
        #expect(page.contains("<div>Can you come?</div>\n<div><br></div>\n<blockquote type=\"cite\""))
        #expect(page.contains("<div>Earlier <i>words</i></div>\n</blockquote>\n<div>Bye</div>\n</blockquote>"))
        #expect(!page.contains("&gt;"), "the marks are a quote block in the page, not text")
        #expect(MailRichText(html: page) == rich)
        #expect(rich.plain == "To buy:\n• milk\n• bread\n1. first\n2. second\n\nOn Monday, Ana wrote:\n> Can you come?\n>\n>> Earlier words\n> Bye")
    }

    @Test func spacesThatMustShowAreKept() {
        let rich = MailRichText([Paragraph([Run("  two first, a  gap, three   here")]), Paragraph([Run("end "), Run(" start", bold: true)])])
        let page = rich.html()
        #expect(page.contains("<div>&nbsp; two first, a &nbsp;gap, three &nbsp; here</div>"))
        #expect(page.contains("<div>end <b>&nbsp;start</b></div>"))
        #expect(MailRichText(html: page) == rich)
        #expect(MailRichText([Paragraph([Run("a\tb")])]).html().contains("a&nbsp;&nbsp;&nbsp; b"))
    }

    @Test func aLinkSaysWhereItLeadsInPlainText() {
        let rich = MailRichText([Paragraph([Run("See "), Run("the ", link: "https://kea.example/x"), Run("plan", bold: true, link: "https://kea.example/x"), Run(", "),
                                             Run("https://kea.example", link: "https://kea.example"), Run(" or "), Run("ana@kea.example", link: "mailto:ana@kea.example")])])
        #expect(rich.plain == "See the plan (https://kea.example/x), https://kea.example or ana@kea.example")
    }

    @Test func onlySafeLinksAndColours() {
        #expect(MailRichText.safeLink("https://kea.example/a?b=c#d") == "https://kea.example/a?b=c#d")
        #expect(MailRichText.safeLink("  mailto:ana@kea.example ") == "mailto:ana@kea.example")
        for bad in ["javascript:alert(1)", "data:text/html,x", "file:///etc/passwd", "kea.example", "https://x.example/\" onclick=\"y", "https://x.example/<b>", "https://x .example", "https://x.example/'a"] {
            #expect(MailRichText.safeLink(bad) == nil, "\(bad)")
        }
        #expect(MailRichText.hex("#A1B2C3") == "#a1b2c3")
        for bad in ["red", "#12345", "#12345g", "rgb(1,2,3)", "#1234567", "#ab\"cde"] { #expect(MailRichText.hex(bad) == nil, "\(bad)") }
        // Nothing typed can break out of the page it is written into.
        let page = MailRichText([Paragraph([Run("<script>alert(1)</script> \"x\" & </div>", bold: true, link: "https://kea.example/?q=\"><script>")])]).html()
        #expect(!page.contains("<script"))
        #expect(page.contains("&lt;script&gt;alert(1)&lt;/script&gt; &quot;x&quot; &amp; &lt;/div&gt;"))
        #expect(!page.contains("<a "), "a link that could close its own quotes is dropped")
    }

    @Test func onlyKeasOwnPagesAreReadBack() {
        #expect(MailRichText(html: "<html><body><p>Hi</p></body></html>") == nil)
        #expect(MailRichText(html: "<div>Hi<img src=\"https://x.example/a.png\"></div>") == nil)
        #expect(MailRichText(html: "<div>Hi</div><script>x()</script>") == nil)
        #expect(MailRichText(html: "<table><tr><td>Hi</td></tr></table>") == nil)
        #expect(MailRichText(html: "<div><b>never closed</div>") == nil)
        #expect(MailRichText(html: "<div>one</div></blockquote>") == nil)
        #expect(MailRichText(html: "<li>no list</li>") == nil)
        #expect(MailRichText(html: "<div>cut off<") == nil)
        // A link or a colour that is not safe is left out, the words stay.
        let read = MailRichText(html: "<div><a href=\"javascript:x()\">click</a> <span style=\"color:expression(1);font-family:Papyrus;font-size:900px\">me</span></div>")
        #expect(read?.paragraphs[0].runs == [Run("click "), Run("me", size: 72)])
        #expect(MailRichText(html: "<div>a &amp; b &lt;c&gt; &#233;&#x41;&nbsp;&bogus; &</div>")?.plain == "a & b <c> éA &bogus; &")
    }

    @Test func manyMailsComeBackTheSame() {
        var seed: UInt64 = 42
        func next(_ below: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(below))
        }
        let words = ["Hello", "a & b", "<tag>", "\"quoted\"", "x  y", "é ü 日本", "1 > 0", "end.", "it's", "50% off"]
        let links = [nil, nil, nil, "https://kea.example/a?b=1&c=2", "mailto:ana@kea.example"]
        for _ in 0..<300 {
            var paragraphs: [Paragraph] = []
            for _ in 0..<(1 + next(6)) {
                var runs: [Run] = []
                for _ in 0..<next(5) {
                    runs.append(Run(words[next(words.count)], bold: next(3) == 0, italic: next(3) == 0, underline: next(4) == 0, strike: next(5) == 0,
                                    font: next(3) == 0 ? MailFonts.all[next(MailFonts.all.count)].name : nil,
                                    size: next(3) == 0 ? MailFonts.sizes[next(MailFonts.sizes.count)] : nil,
                                    color: next(4) == 0 ? MailFonts.inks[next(MailFonts.inks.count)].hex : nil,
                                    link: links[next(links.count)]))
                }
                let kind = next(6)
                // A quoted line starts with its mark and a space, as an answer writes it.
                if kind == 3, !runs.isEmpty { runs.insert(Run(next(2) == 0 ? "> " : ">> "), at: 0) }
                paragraphs.append(Paragraph(runs, list: kind == 0 ? .bullet : (kind == 1 ? .number : .none)))
            }
            let rich = MailRichText(paragraphs)
            let back = MailRichText(html: rich.html())
            #expect(back == rich, "\(rich.html())")
        }
    }

    @Test func aPictureGoesWithTheMailAndNeverComesFromTheWeb() {
        let logo = Run.Picture(id: "kea-logo-1.png", width: 120, height: 40)
        let rich = MailRichText([
            Paragraph([Run("Ana Reyes", bold: true)]),
            Paragraph([Run(Run.pictureMark, bold: true, link: "https://kea.example", picture: logo), Run(" Fernhill")]),
        ])
        #expect(!rich.isPlain)
        #expect(rich.pictures == [logo])
        // A picture is not text: it takes no style of its own, and plain text has no words for it.
        #expect(rich.paragraphs[1].runs[0].bold == false)
        #expect(rich.plain == "Ana Reyes\nhttps://kea.example Fernhill")
        let page = rich.html()
        #expect(page.contains("<a href=\"https://kea.example\"><img src=\"cid:kea-logo-1.png\" width=\"120\" height=\"40\" alt=\"\"></a>"))
        #expect(MailRichText(html: page) == rich)

        // A page that asks for a picture from the web, or by a name that could break out of its place, is not Kea's own.
        #expect(MailRichText(html: "<div><img src=\"https://kea.example/a.png\" width=\"1\" height=\"1\"></div>") == nil)
        #expect(MailRichText(html: "<div><img src=\"cid:a b\" width=\"1\" height=\"1\"></div>") == nil)
        #expect(MailRichText(html: "<div><img src=\"cid:logo\"></div>") == nil)
        #expect(MailRichText([Paragraph([Run(Run.pictureMark, picture: Run.Picture(id: "a\"b", width: 10, height: 10))])]).pictures.isEmpty)
        // The stand-in letter alone, with no picture behind it, is dropped.
        #expect(MailRichText([Paragraph([Run("a" + Run.pictureMark + "b")])]).plain == "ab")
        // Sizes stay sane.
        #expect(MailRichText([Paragraph([Run(Run.pictureMark, picture: Run.Picture(id: "x", width: 0, height: 99_999))])]).pictures == [Run.Picture(id: "x", width: 1, height: 2000)])
    }

    @Test func wordsThatAreTheAddressSayItOnce() {
        #expect(MailRichText([Paragraph([Run("fernhill.example", link: "https://fernhill.example")])]).plain == "fernhill.example")
        #expect(MailRichText([Paragraph([Run("ana@kea.example", link: "mailto:ana@kea.example")])]).plain == "ana@kea.example")
        #expect(MailRichText([Paragraph([Run("our site", link: "https://fernhill.example")])]).plain == "our site (https://fernhill.example)")
    }
}
