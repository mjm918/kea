import XCTest
@testable import KeaCore

final class MailSortTests: XCTestCase {
    // MARK: Kinds

    func testPerson() {
        let facts = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", subject: "Lunch on Friday?",
                                text: "Hi Sam,\n\nAre you free for lunch on Friday? My treat.\n\nDana")
        XCTAssertEqual(MailSort.kind(of: facts), MailSorted(kind: .person, reason: "no bulk signs", sure: false))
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

    // MARK: Codes and sign-ins are machine mail only

    func testAnswerAboutALoginIsNotACodeMail() {
        let facts = Sample.mail(from: "Harbor Hosting <support@harbor.example>", subject: "Re: Case #20417 - portal login",
                                text: "Hello Sam,\n\nI believe you are now able to login to your account. Your verification code is 482913 if it asks.\n\nMira")
        XCTAssertEqual(MailSort.kind(of: facts).kind, .person)
    }

    func testAnswerBehindAFilterTagIsNotACodeMail() {
        for subject in ["SPAM-LOW: Re: Case #20417 - portal login", "RE: SPAM-LOW: RE: Request public IP for the API", "[EXTERNAL] Fwd: sign in to the panel",
                        "FWD: RE: SPAM-LOW: RE: Request public IP for the API"] {
            let facts = Sample.mail(from: "Harbor Hosting <no-reply@harbor.example>", subject: subject,
                                    text: "Use this link to sign in:\nhttps://harbor.example/login?t=9f2c\nYour login code is 482913. It expires in 10 minutes.")
            XCTAssertNotEqual(MailSort.kind(of: facts).kind, .code, subject)
        }
    }

    func testMailThatAnswersAnotherIsNotACodeMail() {
        let facts = Sample.mail(from: "Mira Osei <mira@harbor.example>", subject: "Portal login",
                                text: "Your verification code is 482913.", headers: [("In-Reply-To", "<a1@harborlight.example>")])
        XCTAssertEqual(MailSort.kind(of: facts).kind, .person)
    }

    func testMailToSeveralReadersIsNotACodeMail() {
        let facts = Sample.mail(from: "Fernhill <no-reply@fernhill.example>", to: [Sample.me, "chen@harborlight.example"],
                                subject: "Your Fernhill verification code", text: "Your verification code is 482913.")
        XCTAssertNotEqual(MailSort.kind(of: facts).kind, .code)
    }

    func testMailThatQuotesAnotherIsNotACodeMail() {
        let facts = Sample.mail(from: "Jon Park <jon@fernhill.example>", subject: "Door",
                                text: "The door code is 4821.\n\nOn Mon, 21 Dec 2026 at 09:12, Sam wrote:\n> What is the code for the door?\n> Thanks")
        XCTAssertEqual(MailSort.kind(of: facts).kind, .person)
    }

    func testAPersonAskingForALoginIsNotACodeMail() {
        let facts = Sample.mail(from: "Chen Wei <chen@fernhill.example>", subject: "Request 2nd user login for the billing panel",
                                text: "Hi Tom,\n\nFor https://billing.harbor.example/panel/login we need a second user. Please log in and add one:\nhttps://billing.harbor.example/panel/login\n\nThanks,\nChen")
        XCTAssertEqual(MailSort.kind(of: facts).kind, .person)
    }

    func testAFileSentAlongIsAPersonsDoing() {
        let facts = Sample.mail(from: "Chen Wei <chen@fernhill.example>", subject: "Login form",
                                text: "Your verification code is 482913. It expires in 10 minutes.",
                                headers: [("Content-Type", "multipart/mixed; boundary=\"x\"")])
        XCTAssertEqual(MailSort.kind(of: facts).kind, .person)
    }

    func testWebinarPasscodeIsNotACodeMail() {
        let facts = Sample.mail(from: "Fernhill Events <no-reply@events.fernhill.example>", subject: "Approval workflow with the accounting API",
                                text: "Hello Sam,\n\nThank you for registering for Approval workflow with the accounting API.\n\nJoin the webinar: https://events.fernhill.example/j/88213\nWebinar ID: 882 1345 9921\nPasscode: 482913\n\nAdd to calendar")
        XCTAssertNotEqual(MailSort.kind(of: facts).kind, .code)
    }

    func testInvitationWithAVerifyLinkIsNotACodeMail() {
        let facts = Sample.mail(from: "Fernhill <no-reply@fernhill.example>", subject: "Invitation: planning meeting on Friday",
                                text: "", html: "<p>You are invited. This link expires in 7 days.</p><a href=\"https://fernhill.example/v?t=1\" style=\"background:#06c;padding:12px\">Confirm your email</a>")
        XCTAssertNotEqual(MailSort.kind(of: facts).kind, .code)
    }

    func testCodeFromASenderWithNoMachineNameStillCounts() {
        let named = Sample.mail(from: "Fernhill <accounts@fernhill.example>", subject: "Your Fernhill code", text: "Your verification code is 482913.")
        XCTAssertEqual(MailSort.kind(of: named).kind, .code)
        let expiring = Sample.mail(from: "Fernhill <hello@fernhill.example>", subject: "Welcome back", text: "Your verification code is 482913. It expires in 10 minutes.")
        XCTAssertEqual(MailSort.kind(of: expiring).kind, .code)
    }

    func testSignInLinkFromASenderWithNoMachineNameStillCounts() {
        let facts = Sample.mail(from: "Fernhill <hello@fernhill.example>", subject: "Sign in to Fernhill",
                                text: "Click the link below to sign in:\nhttps://fernhill.example/magic?t=9f2c\nThis link expires in 15 minutes.")
        XCTAssertEqual(MailSort.kind(of: facts), MailSorted(kind: .code, reason: "sign-in link"))
    }

    func testOldWrongCodeMailIsSortedAgainOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-sort-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = MailStore(folder: folder, key: MailSeal.newKey())
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox")])
        func source(_ from: String, _ subject: String, _ text: String) -> Data {
            Data("From: \(from)\r\nTo: \(Sample.me)\r\nSubject: \(subject)\r\nMessage-ID: <\(UUID().uuidString)@x.example>\r\nContent-Type: text/plain\r\n\r\n\(text)\r\n".utf8)
        }
        let answer = source("Harbor Hosting <no-reply@harbor.example>", "Re: portal login", "Your verification code is 482913.")
        let real = source("Fernhill <no-reply@fernhill.example>", "Your Fernhill verification code", "Your verification code is 771204.")
        let ids = try [answer, real].map { raw in
            try XCTUnwrap(store.addLocal(MailDigest.incoming(source: raw, own: [Sample.me]), raw: raw, account: "work", mailbox: "INBOX", own: [Sample.me]))
        }
        // The rules of now already keep the answer out, and feed no code from it to a page.
        XCTAssertEqual(store.message(id: ids[0])?.kind, "notification")
        XCTAssertEqual(store.message(id: ids[0])?.code, "")
        XCTAssertEqual(store.message(id: ids[1])?.kind, "code")
        XCTAssertEqual(store.message(id: ids[1])?.code, "771204")

        store.asAnOlderKeaSortedIt(ids: [ids[0]], code: "482913")
        XCTAssertEqual(store.count(.kind("code", account: nil)), 2)
        XCTAssertEqual(store.sortCodesAgain(own: [Sample.me]), 1)
        XCTAssertEqual(store.message(id: ids[0])?.kind, "notification")
        XCTAssertEqual(store.message(id: ids[0])?.code, "")
        XCTAssertEqual(store.message(id: ids[1])?.kind, "code", "real sign-in mail stays")
        XCTAssertEqual(store.message(id: ids[1])?.code, "771204")
        XCTAssertEqual(store.sortCodesAgain(own: [Sample.me]), 0, "once only")
    }

    func testNotificationFromNoReply() {
        let facts = Sample.mail(from: "Fernhill <no-reply@fernhill.example>", subject: "Dana commented on your document",
                                text: "Dana Reyes left a comment on \"Plan for Q1\".")
        XCTAssertEqual(MailSort.kind(of: facts), MailSorted(kind: .notification, reason: "sender is no-reply", sure: false))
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
        XCTAssertEqual(MailSort.kind(of: facts), MailSorted(kind: .newsletter, reason: "Precedence: bulk", sure: false))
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
