import XCTest
@testable import KeaCore

final class MailSortTests: XCTestCase {
    // MARK: Kinds

    func testPerson() {
        let facts = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", subject: "Lunch on Friday?",
                                text: "Hi Sam,\n\nAre you free for lunch on Friday? My treat.\n\nDana")
        XCTAssertEqual(MailSort.kind(of: facts), MailSorted(kind: .person, reason: "no bulk signs"))
    }

    func testPersonTalkingAboutMoneyStaysAPerson() {
        let facts = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", subject: "Dinner split",
                                text: "You owe me $45.00 for dinner, and I still have your flight book. No rush!")
        XCTAssertEqual(MailSort.kind(of: facts).kind, .person)
    }

    func testOwnMailIsAPerson() {
        let facts = Sample.mail(from: "Sam <\(Sample.me)>", to: ["dana@fernhill.example"], subject: "Invoice 2291",
                                text: "Total: $300.00", headers: [("List-Id", "<x.example>")])
        XCTAssertEqual(MailSort.kind(of: facts).kind, .person)
    }

    func testReceipt() {
        let facts = Sample.mail(from: "Fernhill Store <receipts@shop.fernhill.example>", subject: "Your receipt from Fernhill Store #2291-0042",
                                text: "Thanks for your purchase.\n\nDesk lamp   $39.00\nShipping    $6.00\nTotal       $45.00\n\nPaid with card ending 4242.")
        XCTAssertEqual(MailSort.kind(of: facts), MailSorted(kind: .receipt, reason: "receipt words with an amount"))
    }

    func testInvoiceFromASmallShopWithoutBulkHeaders() {
        let facts = Sample.mail(from: "Riverbend Studio <hello@riverbend.example>", subject: "Invoice INV-2026-0042",
                                text: "Hi Sam, please find the invoice for December.\nAmount due: €1.299,00 by 15 January.")
        XCTAssertEqual(MailSort.kind(of: facts).kind, .receipt)
    }

    func testTravel() {
        let facts = Sample.mail(from: "Hala Air <bookings@halaair.example>", subject: "Your booking confirmation – K7XQ2P",
                                text: "Flight HA 482\nHonolulu (HNL) to Los Angeles (LAX)\nDeparture 21 Dec 2026 14:35\nTotal paid: $412.60\nOnline check-in opens 24 hours before.")
        XCTAssertEqual(MailSort.kind(of: facts), MailSorted(kind: .travel, reason: "flight or booking words"))
    }

    func testNewsletter() {
        let facts = Sample.mail(from: "The Fernhill Weekly <hello@news.fernhill.example>", subject: "The Fernhill Weekly: five quiet ideas",
                                text: "This week we look at five ideas for a calmer desk.",
                                headers: [("List-Unsubscribe", "<https://news.fernhill.example/u/abc>"), ("List-Id", "<weekly.news.fernhill.example>")])
        XCTAssertEqual(MailSort.kind(of: facts), MailSorted(kind: .newsletter, reason: "has List-Unsubscribe"))
    }

    func testPromotion() {
        let facts = Sample.mail(from: "Fernhill Store <deals@shop.fernhill.example>", subject: "Winter sale: 40% off everything",
                                text: "Shop now and save. Free shipping this week only.",
                                headers: [("List-Unsubscribe", "<https://shop.fernhill.example/u/abc>"), ("Precedence", "bulk")])
        XCTAssertEqual(MailSort.kind(of: facts), MailSorted(kind: .promotion, reason: "has List-Unsubscribe, sale words"))
    }

    func testCodeMailBeatsEverythingElse() {
        let facts = Sample.mail(subject: "Your Fernhill verification code", text: "Your verification code is 482913.",
                                headers: [("Auto-Submitted", "auto-generated")])
        XCTAssertEqual(MailSort.kind(of: facts), MailSorted(kind: .code, reason: "one-time code"))
    }

    func testSignInLinkMailIsACodeMail() {
        let html = #"<p>Click the button to sign in. This link expires in 15 minutes.</p><a style="padding:12px;background:#06c" href="https://app.fernhill.example/magic?t=abc">Sign in</a>"#
        XCTAssertEqual(MailSort.kind(of: Sample.mail(subject: "Sign in to Fernhill", html: html)), MailSorted(kind: .code, reason: "sign-in link"))
    }

    func testNotificationFromNoReply() {
        let facts = Sample.mail(from: "Fernhill <no-reply@fernhill.example>", subject: "Dana commented on your document",
                                text: "Dana Reyes left a comment on \"Plan for Q1\".")
        XCTAssertEqual(MailSort.kind(of: facts), MailSorted(kind: .notification, reason: "sender is no-reply"))
    }

    func testNotificationWithListHeaders() {
        let facts = Sample.mail(from: "Dana Reyes <notifications@codehost.example>", subject: "[harbor/app] Fix the login page (#42)",
                                text: "Dana Reyes opened a pull request.",
                                headers: [("List-Id", "harbor/app <app.harbor.codehost.example>"), ("Precedence", "list")])
        XCTAssertEqual(MailSort.kind(of: facts).kind, .notification)
    }

    func testAutoReply() {
        let facts = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", subject: "Automatic reply: Lunch on Friday?",
                                text: "I am away until 4 January.", headers: [("Auto-Submitted", "auto-replied")])
        XCTAssertEqual(MailSort.kind(of: facts), MailSorted(kind: .notification, reason: "Auto-Submitted: auto-replied"))
    }

    func testAutoSubmittedNoIsNotAutomatic() {
        let facts = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", subject: "Hi", text: "Hello!", headers: [("Auto-Submitted", "no")])
        XCTAssertEqual(MailSort.kind(of: facts).kind, .person)
    }

    func testPrecedenceBulkWithoutOtherSigns() {
        let facts = Sample.mail(from: "Fernhill Team <team@fernhill.example>", subject: "Changes to our terms", text: "We updated our terms.",
                                headers: [("PRECEDENCE", "Bulk")])
        XCTAssertEqual(MailSort.kind(of: facts), MailSorted(kind: .newsletter, reason: "Precedence: bulk"))
    }

    func testSaleMailWithPricesIsNotAReceipt() {
        let facts = Sample.mail(from: "Fernhill Store <store@shop.fernhill.example>", subject: "Flash sale: lamps from $19",
                                text: "Your order could arrive by Friday. Lamps from $19.00. Shop now!",
                                headers: [("List-Unsubscribe", "<https://shop.fernhill.example/u/abc>")])
        XCTAssertEqual(MailSort.kind(of: facts).kind, .promotion)
    }

    // MARK: Needs reply

    private let question = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", subject: "Q1 plan",
                                       text: "Hi Sam,\n\nCould you send me the Q1 plan by Thursday?\n\nThanks,\nDana", date: Sample.day(0))

    func testNeedsReplyWhenAPersonAsksTheUser() {
        XCTAssertTrue(MailSort.needsReply(thread: [question]))
    }

    func testNoReplyNeededAfterTheUserAnswered() {
        let answer = Sample.mail(from: Sample.me, to: ["dana@fernhill.example"], subject: "Re: Q1 plan", text: "Here it is.", date: Sample.day(1))
        XCTAssertFalse(MailSort.needsReply(thread: [question, answer]))
        XCTAssertFalse(MailSort.needsReply(thread: [answer, question]), "order in the list does not matter, dates do")
    }

    func testNoReplyNeededWhenOnlyOnCc() {
        let facts = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", to: ["lee@fernhill.example"], cc: [Sample.me],
                                subject: "Q1 plan", text: "Lee, can you send the plan?")
        XCTAssertFalse(MailSort.needsReply(thread: [facts]))
    }

    func testNoReplyNeededForStatementsAndMachines() {
        let thanks = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", subject: "Re: Q1 plan", text: "Got it, thanks!")
        XCTAssertFalse(MailSort.needsReply(thread: [thanks]))
        let machine = Sample.mail(from: "Fernhill <no-reply@fernhill.example>", subject: "How did we do?", text: "Can you rate your visit?")
        XCTAssertFalse(MailSort.needsReply(thread: [machine]))
    }

    func testQuestionOnlyInQuotedTextDoesNotCount() {
        let reply = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", subject: "Re: Lunch on Friday?", text: """
            Sounds good, see you there.

            On Mon, 21 Dec 2026 at 10:00, Sam <sam@harborlight.example> wrote:
            > Are you free for lunch on Friday?
            > Where should we go?
            """)
        XCTAssertFalse(MailSort.needsReply(thread: [reply]))
    }

    func testLinkWithQueryIsNotAQuestion() {
        let facts = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", subject: "The doc",
                                text: "Here is the doc: https://docs.fernhill.example/view?id=42&mode=read")
        XCTAssertFalse(MailSort.needsReply(thread: [facts]))
    }

    func testRequestWithoutQuestionMark() {
        let facts = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", subject: "Contract", text: "Please confirm the dates when you can.")
        XCTAssertTrue(MailSort.needsReply(thread: [facts]))
    }

    func testEmptyThread() {
        XCTAssertFalse(MailSort.needsReply(thread: []))
        XCTAssertFalse(MailSort.waitingOnOthers(thread: [], now: Sample.day(9), after: 3))
    }

    // MARK: Waiting on others

    private let asked = Sample.mail(from: Sample.me, to: ["dana@fernhill.example"], subject: "Contract dates",
                                    text: "Hi Dana,\n\nCan you confirm the dates?\n\nSam", date: Sample.day(0))

    func testWaitingAfterEnoughDays() {
        XCTAssertFalse(MailSort.waitingOnOthers(thread: [asked], now: Sample.day(2), after: 3))
        XCTAssertTrue(MailSort.waitingOnOthers(thread: [asked], now: Sample.day(3), after: 3))
        XCTAssertTrue(MailSort.waitingOnOthers(thread: [asked], now: Sample.day(30), after: 3))
    }

    func testNotWaitingOnceSomeoneAnswered() {
        let answer = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", subject: "Re: Contract dates", text: "Yes, confirmed.", date: Sample.day(1))
        XCTAssertFalse(MailSort.waitingOnOthers(thread: [asked, answer], now: Sample.day(30), after: 3))
    }

    func testNotWaitingWhenNothingWasAsked() {
        let note = Sample.mail(from: Sample.me, to: ["dana@fernhill.example"], subject: "Contract dates", text: "The dates are fine. Thanks!", date: Sample.day(0))
        XCTAssertFalse(MailSort.waitingOnOthers(thread: [note], now: Sample.day(30), after: 3))
    }

    func testNotWaitingOnANoteToSelf() {
        let note = Sample.mail(from: Sample.me, to: [Sample.me], subject: "Remember?", text: "Did I pay the rent?", date: Sample.day(0))
        XCTAssertFalse(MailSort.waitingOnOthers(thread: [note], now: Sample.day(30), after: 3))
        XCTAssertFalse(MailSort.waitingOnOthers(thread: [asked], now: Sample.day(30), after: -1))
    }

    func testFreshTextDropsQuotesAndSignature() {
        let fresh = MailSort.fresh("Yes.\n\n-- \nDana Reyes\nDo you like our new site?\n")
        XCTAssertEqual(fresh.trimmingCharacters(in: .whitespacesAndNewlines), "Yes.")
        XCTAssertEqual(MailSort.fresh("Fine.\n\n-----Original Message-----\nFrom: Sam\nWhy?").trimmingCharacters(in: .whitespacesAndNewlines), "Fine.")
    }
}
