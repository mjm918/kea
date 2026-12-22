import XCTest
@testable import KeaCore

final class MailHTMLTests: XCTestCase {
    private func safe(_ html: String, remote: Bool = false, cid: (String) -> String? = { _ in nil }) -> MailSafeHTML {
        MailHTML.safe(html, allowRemote: remote, cid: cid)
    }

    private func lowered(_ html: String, remote: Bool = false) -> String {
        safe(html, remote: remote).html.lowercased()
    }

    // MARK: Things that run

    func testScriptsGoWithTheirInside() {
        XCTAssertEqual(safe("<p>Hi</p><script>alert(1)</script><p>there</p>").html, "<p>Hi</p><p>there</p>")
        XCTAssertEqual(safe("<P>Hi</P><SCRIPT TYPE='text/javascript'>alert(1)</SCRIPT >").html, "<p>Hi</p>")
        XCTAssertEqual(safe("<p>a</p><script>if (a < b) { x = '</p>' }</script><p>b</p>").html, "<p>a</p><p>b</p>")
    }

    func testBrokenAndNestedScriptTags() {
        XCTAssertFalse(lowered("<scr<script>x</script>ipt>alert(1)</scr</script>ipt>").contains("<script"))
        XCTAssertEqual(safe("<p>ok</p><script>alert(1)").html, "<p>ok</p>")
        XCTAssertEqual(safe("<p>ok</p><script src=https://x.example/a.js").html, "<p>ok</p>")
        XCTAssertFalse(lowered("<script/src=x>1</script><b>b</b>").contains("script"))
        XCTAssertFalse(lowered("<!--><script>alert(1)</script>-->").contains("<script"))
        XCTAssertFalse(lowered("<!-- a --!><script>alert(1)</script>").contains("alert"))
    }

    func testHandlersAreDropped() {
        let out = lowered(#"<img src="data:image/png;base64,AAAA" onerror="alert(1)" ONLOAD=alert(2) alt="x"><body onload='x()'><div onclick=x() title="keep">t</div>"#)
        XCTAssertFalse(out.contains("onerror"))
        XCTAssertFalse(out.contains("onload"))
        XCTAssertFalse(out.contains("onclick"))
        XCTAssertFalse(out.contains("alert"))
        XCTAssertTrue(out.contains(#"title="keep""#))
        XCTAssertTrue(out.contains(#"src="data:image/png;base64,aaaa""#))
    }

    func testJavascriptAndDataLinks() {
        let nasty = [
            #"<a href="javascript:alert(1)">x</a>"#,
            #"<a href="JaVaScRiPt:alert(1)">x</a>"#,
            #"<a href="  javascript:alert(1)">x</a>"#,
            #"<a href="&#106;avascript:alert(1)">x</a>"#,
            #"<a href="&#x6A;avascript&colon;alert(1)">x</a>"#,
            #"<a href="&#106avascript:alert(1)">x</a>"#,
            "<a href=\"java\tscript:alert(1)\">x</a>",
            "<a href=\"java&#9;script:alert(1)\">x</a>",
            "<a href=\"jav&NewLine;ascript:alert(1)\">x</a>",
            "<a href=\"\u{1}javascript:alert(1)\">x</a>",
            #"<a href=javascript:alert(1)>x</a>"#,
            #"<a href='vbscript:msgbox(1)'>x</a>"#,
            #"<a href="data:text/html,<script>alert(1)</script>">x</a>"#,
            #"<a href="file:///etc/passwd">x</a>"#,
            #"<a href="x-odd-app://open?it=1">x</a>"#,
        ]
        for html in nasty {
            XCTAssertEqual(safe(html).html, #"<a rel="noopener noreferrer">x</a>"#, html)
        }
    }

    func testGoodLinksStayAndGetRel() {
        XCTAssertEqual(safe(#"<a href="https://fernhill.example/a?x=1&amp;y=2#top" target="_blank" rel="opener">x</a>"#).html,
                       #"<a href="https://fernhill.example/a?x=1&amp;y=2#top" target="_blank" rel="noopener noreferrer">x</a>"#)
        XCTAssertEqual(safe(#"<A HREF='mailto:dana@fernhill.example'>x</A>"#).html, #"<a href="mailto:dana@fernhill.example" rel="noopener noreferrer">x</a>"#)
        XCTAssertEqual(safe(#"<a href="//fernhill.example/a">x</a>"#).html, #"<a href="https://fernhill.example/a" rel="noopener noreferrer">x</a>"#)
        XCTAssertEqual(safe(##"<a href="#part2">x</a>"##).html, ##"<a href="#part2" rel="noopener noreferrer">x</a>"##)
        XCTAssertEqual(safe(#"<a href="tel:+14155550134">x</a>"#).html, #"<a href="tel:+14155550134" rel="noopener noreferrer">x</a>"#)
    }

    func testFramesObjectsFormsAndHeadTricks() {
        let html = """
            <html><head><base href="https://evil.example/"><meta http-equiv="refresh" content="0;url=https://evil.example/">
            <meta charset="utf-8"><link rel="stylesheet" href="https://evil.example/a.css"><link rel=import href=x>
            <title>Hello</title></head><body>
            <iframe src="https://evil.example/"><p>inside</p></iframe>
            <object data="x.swf"><embed src="x.swf"><p>fallback</p></object>
            <embed src="y.swf">
            <form action="https://evil.example/post" method="post"><input name="q"><button formaction="https://evil.example/2">Go</button></form>
            <svg onload="alert(1)"><script>alert(2)</script><circle r="4"/></svg>
            <math><mi xlink:href="javascript:alert(3)">x</mi></math>
            <p>kept</p></body></html>
            """
        let out = lowered(html)
        for gone in ["<base", "http-equiv", "<link", "<title", "hello", "<iframe", "inside", "<object", "<embed", "fallback", "<form", "action", "<svg", "<math", "alert", "evil.example"] {
            XCTAssertFalse(out.contains(gone), gone)
        }
        XCTAssertTrue(out.contains(#"<meta charset="utf-8">"#))
        XCTAssertTrue(out.contains(#"<input name="q">"#))
        XCTAssertTrue(out.contains("<button>go</button>"))
        XCTAssertTrue(out.contains("<p>kept</p>"))
    }

    func testTagHiddenInAnAttributeOfATextarea() {
        let out = lowered(#"<textarea><img title="</textarea><img src=x onerror=alert(1)>"></textarea>"#)
        XCTAssertFalse(out.contains("onerror"))
        XCTAssertFalse(out.contains("alert"))
    }

    func testAttributeValuesCannotBreakOut() {
        let out = safe(#"<p title='"><script>alert(1)</script>' class=a>x</p>"#).html
        XCTAssertEqual(out, #"<p title="&quot;&gt;&lt;script&gt;alert(1)&lt;/script&gt;" class="a">x</p>"#)
        XCTAssertEqual(safe("<p \"onmouseover=alert(1) a='>x</p>").html, "")
        XCTAssertEqual(safe("a < b and <3 and <p>c</p> <").html, "a &lt; b and &lt;3 and <p>c</p> &lt;")
    }

    func testUnclosedQuoteSwallowsTheRest() {
        XCTAssertEqual(safe(#"<p>ok</p><a href="https://x.example>link</a><script>alert(1)</script>"#).html, "<p>ok</p>")
    }

    func testNestedAndBrokenHTMLPassesThrough() {
        XCTAssertEqual(safe("<div><p>Hello <b>world</div></i><br/>").html, "<div><p>Hello <b>world</div></i><br>")
        XCTAssertEqual(safe("<TABLE><TR><TD COLSPAN=2 ALIGN=center>x</TD></TR></TABLE>").html,
                       #"<table><tr><td colspan="2" align="center">x</td></tr></table>"#)
        XCTAssertEqual(safe("<p>caf&eacute; &amp; cr&egrave;me &lt;b&gt;</p>").html, "<p>caf&eacute; &amp; cr&egrave;me &lt;b&gt;</p>")
        XCTAssertEqual(safe("<![CDATA[x]]><?xml version='1.0'?><!DOCTYPE html><p>y</p><!-- note -->").html, "<p>y</p>")
    }

    // MARK: Remote pictures

    func testRemotePicturesAreHeldBack() {
        let html = """
            <img src="https://cdn.fernhill.example/hero.jpg" width="600" height="200" alt="Hero">
            <IMG SRC='HTTP://cdn.fernhill.example/b.png' alt=b>
            <img src="//cdn.fernhill.example/c.png">
            <img src="data:image/gif;base64,R0lGOD" alt="dot">
            """
        let off = safe(html)
        XCTAssertEqual(off.heldBack, 3)
        XCTAssertEqual(off.trackers, 0)
        XCTAssertFalse(off.html.lowercased().contains("cdn.fernhill.example"))
        XCTAssertTrue(off.html.contains(#"<img width="600" height="200" alt="Hero">"#))
        XCTAssertTrue(off.html.contains("data:image/gif;base64,R0lGOD"))

        let on = safe(html, remote: true)
        XCTAssertEqual(on.heldBack, 0)
        XCTAssertTrue(on.html.contains(#"src="https://cdn.fernhill.example/hero.jpg""#))
        XCTAssertTrue(on.html.contains(#"src="HTTP://cdn.fernhill.example/b.png""#))
        XCTAssertTrue(on.html.contains(#"src="https://cdn.fernhill.example/c.png""#))
    }

    func testSrcsetAndBackground() {
        let html = """
            <img src="https://cdn.fernhill.example/a.jpg" srcset="https://cdn.fernhill.example/a.jpg 1x,
              https://cdn.fernhill.example/a@2x.jpg 2x" alt="a">
            <picture><source srcset="https://cdn.fernhill.example/a.webp"><img alt="p"></picture>
            <table background="https://cdn.fernhill.example/bg.png"><tr><td BACKGROUND=https://cdn.fernhill.example/cell.png>x</td></tr></table>
            """
        let off = safe(html)
        XCTAssertEqual(off.heldBack, 3)
        XCTAssertFalse(off.html.contains("srcset"))
        XCTAssertFalse(off.html.contains("background"))
        XCTAssertFalse(off.html.contains("cdn.fernhill.example"))

        let on = safe(html, remote: true)
        XCTAssertEqual(on.heldBack, 0)
        XCTAssertTrue(on.html.contains("a@2x.jpg 2x"))
        XCTAssertTrue(on.html.contains(#"background="https://cdn.fernhill.example/bg.png""#))
        XCTAssertFalse(on.html.contains("<source"))
    }

    func testOddPictureAddressesAreDropped() {
        for source in ["javascript:alert(1)", "x.png", "/x.png", "\\\\evil.example\\x.png", "file:///x.png", "data:text/html;base64,AAAA", "ftp://x.example/a.png"] {
            let out = safe("<img src=\"\(source)\" srcset=\"\(source) 1x\" alt=\"a\">", remote: true)
            XCTAssertEqual(out.html, #"<img alt="a">"#, source)
            XCTAssertEqual(out.heldBack, 0)
        }
    }

    func testCssUrlsInStyleBlocksAndAttributes() {
        let html = """
            <style type="text/css"><!--
              @import url("https://evil.example/a.css");
              @IMPORT 'https://evil.example/b.css';
              .hero { background: #fff URL( 'https://cdn.fernhill.example/hero.png' ) no-repeat; color: red }
              .dot { background-image: url(data:image/png;base64,AAAA) }
              .x { width: expression(alert(1)); behavior: url(x.htc) }
            --></style>
            <div style="background:url(https://cdn.fernhill.example/row.png);color:blue">x</div>
            <td style='background-image:url("https://cdn.fernhill.example/cell.png")'>y</td>
            """
        let off = safe(html)
        let text = off.html.lowercased()
        XCTAssertEqual(off.heldBack, 3)
        for gone in ["@import", "evil.example", "cdn.fernhill.example", "expression", "behavior", "<!--", "x.htc"] {
            XCTAssertFalse(text.contains(gone), gone)
        }
        XCTAssertTrue(text.contains("background: #fff none no-repeat; color: red"))
        XCTAssertTrue(text.contains(#"url("data:image/png;base64,aaaa")"#))
        XCTAssertTrue(text.contains(#"style="background:none;color:blue""#))

        let on = safe(html, remote: true)
        XCTAssertEqual(on.heldBack, 0)
        XCTAssertTrue(on.html.contains(#"url("https://cdn.fernhill.example/hero.png")"#))
        XCTAssertTrue(on.html.contains(#"style="background:url(&quot;https://cdn.fernhill.example/row.png&quot;);color:blue""#))
        XCTAssertFalse(on.html.lowercased().contains("@import"))
    }

    func testCssTricks() {
        // Backslash spelling of "url(".
        XCTAssertEqual(safe(#"<p style="background:\75 rl(https://t.example/p.png)">x</p>"#).html, "<p>x</p>")
        XCTAssertEqual(safe(#"<p style="background:u\rl(https://t.example/p.png)">x</p>"#).html, "<p>x</p>")
        // A comment in the middle of the word.
        XCTAssertFalse(lowered(#"<p style="background:ur/**/l(https://t.example/p.png)">x</p>"#).contains("url("))
        // No closing bracket: a browser would close it by itself.
        XCTAssertFalse(lowered(#"<p style='color:red;background:url("https://t.example/p.png'>x</p>"#).contains("url("))
        XCTAssertFalse(lowered(#"<p style="background:url(https://t.example/p.png">x</p>"#).contains("url("))
        XCTAssertFalse(lowered("<style>p{background:url(https://t.example/p.png</style><p>x</p>").contains("url("))
        // An import rebuilt from two halves.
        XCTAssertFalse(lowered("<style>@im@import x;port url(https://t.example/a.css);</style>", remote: true).contains("@import"))
        // A picture loaded from a bare string.
        let set = safe(#"<p style="background-image:-webkit-image-set('https://t.example/p.png' 1x, 'https://t.example/p2.png' 2x)">x</p>"#)
        XCTAssertFalse(set.html.contains("t.example"))
        XCTAssertEqual(set.heldBack, 1)
        // A style block cannot close itself early with a hidden tag.
        XCTAssertFalse(lowered("<style>p{color:red}</style ><script>alert(1)</script>").contains("alert"))
        XCTAssertFalse(lowered("<style>a{content:'<img src=x onerror=alert(1)>'}</style>").contains("<img"))
    }

    // MARK: Trackers

    func testTrackingPixelsAreAlwaysDropped() {
        let html = """
            <p>News</p>
            <img src="https://t.fernhill.example/o/abc.gif" width="1" height="1" alt="">
            <img src="https://t.fernhill.example/o/def.gif" style="display:none">
            <img src="https://t.fernhill.example/o/ghi.gif" style="width:1px;height:1px;border:0">
            <img src="https://t.fernhill.example/o/jkl.gif" width="0" height="0" hidden>
            <img src="https://acme.list-manage.com/track/open.php?u=1&id=2" alt="">
            <img src="https://click.fernhill.example/wf/open?upn=abc" height="40" width="40">
            <img src="https://cdn.fernhill.example/hero.jpg" width="600" height="200">
            <img src="https://cdn.fernhill.example/line.gif" width="600" height="1">
            <img src="data:image/gif;base64,R0lGOD" width="1" height="1">
            """
        for remote in [false, true] {
            let out = safe(html, remote: remote)
            XCTAssertEqual(out.trackers, 6, "remote \(remote)")
            XCTAssertEqual(out.heldBack, remote ? 0 : 2, "remote \(remote)")
            XCTAssertFalse(out.html.contains("t.fernhill.example"))
            XCTAssertFalse(out.html.contains("list-manage"))
            XCTAssertFalse(out.html.contains("/wf/open"))
            XCTAssertTrue(out.html.contains("data:image/gif;base64,R0lGOD"))
            XCTAssertEqual(out.html.contains("hero.jpg"), remote)
        }
    }

    // MARK: Pictures inside the mail

    func testCidPicturesGoThroughTheClosure() {
        let html = #"<img src="cid:logo@fernhill" alt="l"><img src="CID:missing" alt="m"><div style="background:url(cid:bg1)">x</div>"#
        let out = safe(html) { name in
            name == "logo@fernhill" ? "kea-mail://part/7" : name == "bg1" ? "kea-mail://part/8" : nil
        }
        XCTAssertEqual(out.html, #"<img src="kea-mail://part/7" alt="l"><img alt="m"><div style="background:url(&quot;kea-mail://part/8&quot;)">x</div>"#)
        XCTAssertEqual(out.heldBack, 0)
    }

    // MARK: Plain text

    func testPlainText() {
        let html = """
            <html><head><title>Ignore me</title><style>p{color:red}</style><script>var x = "<p>no</p>"</script></head>
            <body><h1>Hello&nbsp;Sam</h1><p>Your total is&#32;<b>$45.00</b> &amp; thanks.<br>See you</p>
            <table><tr><td>Total</td><td>$45.00</td></tr><tr><td>Paid</td><td>Yes</td></tr></table>
            <!-- hidden --><div>caf&eacute; &#x2713; &unknown; &#0; &#xD800;</div></body></html>
            """
        XCTAssertEqual(MailHTML.plain(html), "Hello Sam\n\nYour total is $45.00 & thanks.\nSee you\n\nTotal $45.00\n\nPaid Yes\n\ncafé ✓ &unknown; \u{FFFD} \u{FFFD}")
        XCTAssertEqual(MailHTML.plain(""), "")
        XCTAssertEqual(MailHTML.plain("just text"), "just text")
    }

    func testNeverCrashesAndNeverLeaksAScript() {
        // These are hostile samples for the cleaner to defuse. They are only ever text here; nothing runs them.
        let odd = [
            "", "<", ">", "<>", "</", "</>", "<!", "<!-", "<!--", "<!-->", "<!--->", "<?", "<a", "<a ", "<a b", "<a b=", "<a b='", "<a b=\"c",
            "<a/", "<a//>", "<=>", "< a>", "<a =b>", "<a b = c d = 'e'>", "<style>", "<style></style", "</style>", "<script>", "<plaintext><script>x",
            "<textarea>", "<title>x", "<svg><svg></svg>", "<object><object></object>x", "&#", "&#x", "&#99999999999999999999;", "&;", "&a",
            "<img src=>", "<img srcset=,,,>", "<p style=>", "<p style='url('>", "<p style='\\'>", "<p style='/*'>", "<a href='\u{0}'>",
            String(repeating: "<div>", count: 2000), String(repeating: "<", count: 2000), String(repeating: "<a b=", count: 500),
            "\u{FEFF}<p>\u{202E}x</p>", "<p>👩‍👩‍👧</p>", "<IMG SRC=\"jav&#x0A;ascript:alert(1);\">", "<<script>alert(1)//<</script>",
            "<img src=x:alert(1) onerror=eval(src)>", "<svg/onload=alert(1)>", "<body/onload=alert(1)>", "<iframe srcdoc='<script>alert(1)</script>'>",
            "<a href=\"data:text/html;base64,PHNjcmlwdD4=\">x</a>", "<x:script xmlns:x='http://www.w3.org/1999/xhtml'>alert(1)</x:script>",
            "<noscript><p title=\"</noscript><img src=x onerror=alert(1)>\">", "<xmp><script>alert(1)</script></xmp>", "<image src=x onerror=alert(1)>",
        ]
        for html in odd {
            for remote in [false, true] {
                let out = safe(html, remote: remote).html
                // Read the cleaned HTML again, the way a browser would, and look at what it really holds.
                for piece in MailMarkup.pieces(out) {
                    switch piece {
                    case .open(let tag):
                        XCTAssertFalse(["script", "iframe", "object", "embed", "form", "base", "link", "svg", "noscript"].contains(tag.name), html)
                        XCTAssertFalse(tag.attrs.contains { $0.name.hasPrefix("on") || $0.name == "srcdoc" || $0.name == "action" }, html)
                        for value in [tag.attr("href"), tag.attr("src")].compactMap({ $0 }) {
                            let scheme = MailHTML.scheme(of: MailHTML.tidy(address: value)) ?? ""
                            XCTAssertFalse(["javascript", "vbscript", "file"].contains(scheme), html)
                        }
                    case .raw(let name, _):
                        XCTAssertTrue(name == "style" || name == "textarea", html)
                    default:
                        break
                    }
                }
                // Cleaning the cleaned HTML changes nothing more: nothing was left half-done.
                XCTAssertEqual(safe(out, remote: remote).html, out, html)
            }
            _ = MailHTML.plain(html)
            _ = MailMarkup.anchors(in: html)
        }
    }
}
