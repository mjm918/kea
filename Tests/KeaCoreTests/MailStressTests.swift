import XCTest
@testable import KeaCore

/// Big, hostile input must not make any rule slow. Each sample is built to hit a pattern in its worst spot.
final class MailStressTests: XCTestCase {
    private func rep(_ text: String, _ count: Int) -> String { String(repeating: text, count: count) }

    private func timed(_ limit: TimeInterval = 4, _ name: String, _ work: () -> Void) {
        let start = Date()
        work()
        let took = Date().timeIntervalSince(start)
        XCTAssertLessThan(took, limit, "\(name) took \(took) s")
    }

    func testHugeHostileHTMLIsCleanedFast() {
        let samples: [String] = [
            "<style>" + rep("url(", 20_000) + "</style>",
            "<p style=\"" + rep("url(", 20_000) + "\">x</p>",
            "<style>" + rep("url(\"", 13_333) + "</style>",
            "<style>" + rep("java", 6_666) + rep("script:", 6_666) + rep("expres", 3_000) + rep("sion(", 3_000) + "</style>",
            "<style>" + rep("@im", 6_666) + rep("port x;", 6_666) + "</style>",
            "<style>" + rep("-webkit-image-set(", 6_666) + "</style>",
            "<style>" + rep("image-set('https://t.example/a' 1x) ", 2_666) + "</style>",
            "<style>" + rep("/*", 26_666) + "</style>",
            "<p style=\"" + rep("\\75 ", 13_333) + "\">x</p>",
            rep("<div>", 13_333) + rep("</p>", 13_333),
            rep("<a href=https://a.example/x>", 6_666) + rep("</td>", 6_666),
            rep("<img src=https://t.example/p.gif style=\"width:1" + rep(" ", 133) + "x\">", 100),
            "<img src=https://t.example/p.gif style=\"" + rep("width:1 ", 10_000) + "\">",
            rep("<", 66_666), rep("<!--", 20_000), rep("</", 33_333), rep("<a b=", 16_666), rep("&#", 33_333), rep("&amp", 20_000),
            "<svg>" + rep("<svg>", 16_666), "<object>" + rep("<p>x</p>", 10_000),
            "<p " + rep("a=b ", 20_000) + ">x</p>",
            "<img srcset=\"" + rep("https://a.example/x.png 1x,", 6_666) + "\">",
        ]
        timed(8, "safe + plain + anchors") {
            for html in samples {
                for remote in [false, true] {
                    let out = MailHTML.safe(html, allowRemote: remote, cid: { _ in nil }).html.lowercased()
                    XCTAssertFalse(out.contains("url("))
                    XCTAssertFalse(out.contains("javascript:"))
                    XCTAssertFalse(out.contains("@import"))
                    XCTAssertFalse(out.contains("expression("))
                }
                _ = MailHTML.plain(html)
                _ = MailMarkup.anchors(in: html)
            }
        }
    }

    func testHugeHostileTextIsReadFast() {
        let samples: [String] = [
            rep("9", 66_666), rep("1 ", 33_333), rep("123456 ", 10_000), rep("code ", 13_333), rep("otp code 482913 ", 4_000),
            rep("a", 66_666) + "@", rep("a.", 33_333), rep("x@", 33_333), rep("https://", 10_000),
            "verification code" + rep(" ", 33_333) + "482913", "tracking number" + rep(" \n", 20_000) + "x",
            "Total" + rep(" ", 33_333) + "$1", rep("Total $1 ", 6_666), rep("1 234 ", 13_333) + "EUR", rep("1,234.", 13_333),
            rep("Flight HA 482 ", 5_000), rep("On ", 20_000) + "wrote:", rep("?", 33_333), rep("\n", 66_666),
            rep("order number: ", 5_000), rep("booking reference ", 4_000), rep("X7K9Q2 ", 10_000), rep("G-123456 ", 8_333),
            rep("unsubscribe ", 6_666), rep("sign in ", 10_000), rep("👩‍👩‍👧", 6_666), rep("é", 33_333), rep("\u{202E}\u{200B}", 20_000),
        ]
        timed(8, "all text rules") {
            for text in samples {
                let facts = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", subject: String(text.prefix(2_000)), text: text,
                                        headers: [("List-Unsubscribe", text), ("Reply-To", text), ("Authentication-Results", "mx.google.com; " + text)])
                _ = MailSigns.code(in: facts)
                _ = MailSigns.signInLink(in: facts)
                _ = MailUnsubscribe.parse(facts)
                _ = MailUnsubscribe.bodyLink(in: facts)
                _ = MailSenderCheck.check(facts, trustedServers: ["google.com"], knownDomains: ["fernhill.example"])
                _ = MailSort.kind(of: facts)
                _ = MailSort.needsReply(thread: [facts])
                _ = MailCards.find(in: facts)
            }
        }
    }

    func testOddSendersAndHeaders() {
        let long = rep("a", 33_333)
        timed(4, "odd senders") {
            for address in [long, long + "@" + long, "noreply" + long + "!", long + "@" + rep("a.", 16_666) + "example", rep("@", 16_666)] {
                let facts = MailFacts(headers: [MailHeader("Authentication-Results", rep("mx.google.com; dkim=pass header.d=", 1_000)),
                                                MailHeader("Authentication-Results", "mx.google.com; " + rep("(", 16_666)),
                                                MailHeader("Precedence", long), MailHeader("Auto-Submitted", long)],
                                      from: MailPerson(name: long + " <" + address + ">", address: address),
                                      to: [MailPerson(address: address)], subject: "Hi", text: "Hi", mine: [address])
                _ = MailSenderCheck.check(facts, trustedServers: ["google.com", long], knownDomains: [long, long + ".example"])
                _ = MailSort.kind(of: facts)
                _ = MailSort.waitingOnOthers(thread: [facts, facts], now: Date(), after: 1)
            }
        }
    }
}
