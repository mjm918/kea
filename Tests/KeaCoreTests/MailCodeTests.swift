import XCTest
@testable import KeaCore

final class MailCodeTests: XCTestCase {
    private func code(subject: String = "", text: String = "", html: String = "") -> MailCode? {
        MailSigns.code(in: Sample.mail(subject: subject, text: text, html: html))
    }

    // MARK: Finds

    func testCodeAfterItsLabelWithFooterNoise() {
        let found = code(subject: "Your Fernhill verification code", text: """
            Hi Sam,

            Your verification code is 482913. It expires in 10 minutes.

            If you did not ask for this, you can ignore this mail.

            © 2026 Fernhill Inc., 500 Howard St, San Francisco, CA 94103
            Questions? Call +1 (415) 555-0134
            """)
        XCTAssertEqual(found, MailCode(code: "482913", shown: "482913", sure: .strong))
    }

    func testGroupedWithSpaceIsTypedWithoutIt() {
        let found = code(text: "Your Fernhill login code is 481 920\n\nDo not share it.")
        XCTAssertEqual(found, MailCode(code: "481920", shown: "481 920", sure: .strong))
    }

    func testGroupedWithHyphen() {
        let found = code(text: "Use security code 481-920 to finish signing in.")
        XCTAssertEqual(found?.code, "481920")
        XCTAssertEqual(found?.shown, "481-920")
        XCTAssertEqual(found?.sure, .strong)
    }

    func testLetterPrefixIsNotTyped() {
        let found = code(subject: "G-123456 is your Glimmer verification code", text: "G-123456 is your Glimmer verification code.")
        XCTAssertEqual(found, MailCode(code: "123456", shown: "G-123456", sure: .strong))
    }

    func testCodeOnlyInSubject() {
        let found = code(subject: "482913 is your Fernhill code", text: "Enter it on the page to sign in. It works once.")
        XCTAssertEqual(found?.code, "482913")
        XCTAssertEqual(found?.sure, .strong)
    }

    func testSubjectWithDashAndStrongPhrase() {
        let found = code(subject: "Fernhill security code – 771204", text: "See the subject line.")
        XCTAssertEqual(found?.code, "771204")
        XCTAssertEqual(found?.sure, .strong)
    }

    func testAloneOnItsLineInHTML() {
        let found = code(subject: "Sign in to Fernhill", html: """
            <html><head><style>.big{font-size:32px;width:482000px}</style></head><body>
            <p>Use the code below to sign in to Fernhill.</p>
            <table><tr><td class="big" style="letter-spacing:6px"><b>739201</b></td></tr></table>
            <p>This code expires in 10 minutes. If you didn't request it, ignore this email.</p>
            <p style="font-size:11px">&copy; 2026 Fernhill Inc. &middot; 500 Howard St &middot; 94103</p>
            </body></html>
            """)
        XCTAssertEqual(found, MailCode(code: "739201", shown: "739201", sure: .strong))
    }

    func testOneDigitPerCell() {
        let found = code(html: """
            <p>Your verification code</p>
            <table><tr><td>4</td><td>8</td><td>2</td><td>9</td><td>1</td><td>3</td></tr></table>
            <p>Never share this code.</p>
            """)
        XCTAssertEqual(found?.code, "482913")
        XCTAssertEqual(found?.sure, .strong)
    }

    func testAloneOnLineUnderStrongSubject() {
        let found = code(subject: "Your Fernhill verification code", text: "Hello Sam,\n\n482913\n\nThanks,\nThe Fernhill team")
        XCTAssertEqual(found?.code, "482913")
        XCTAssertEqual(found?.sure, .strong)
    }

    func testMarkdownBold() {
        XCTAssertEqual(code(text: "Your verification code is **482913**")?.code, "482913")
    }

    func testLettersAndDigits() {
        let found = code(text: "Your Fernhill verification code is: X7K9Q2\n\nIt expires in 5 minutes.")
        XCTAssertEqual(found, MailCode(code: "X7K9Q2", shown: "X7K9Q2", sure: .strong))
    }

    func testFourDigitPin() {
        let found = code(text: "Your PIN is 4829. Use it to confirm your login.")
        XCTAssertEqual(found?.code, "4829")
        XCTAssertEqual(found?.sure, .strong)
    }

    func testCodeNextToCardTail() {
        let found = code(text: "Your one-time password for the card ending 4242 is 771203. Valid for 3 minutes.")
        XCTAssertEqual(found?.code, "771203")
        XCTAssertEqual(found?.sure, .strong)
    }

    func testCodeNextToAPrice() {
        let found = code(text: "Confirm your payment of $45.00 to Fernhill with one-time password 903114.")
        XCTAssertEqual(found?.code, "903114")
    }

    func testYearNextToACode() {
        let found = code(text: "© 2026 Fernhill. Welcome back in 2026!\nYour one-time passcode: 5521\nSent 21 Dec 2026 at 10:30.")
        XCTAssertEqual(found?.code, "5521")
        XCTAssertEqual(found?.sure, .strong)
    }

    func testCodeThatLooksLikeAYearNeedsATightLabel() {
        XCTAssertEqual(code(text: "Your verification code is 2031")?.code, "2031")
        XCTAssertNil(code(text: "Your verification code was used again in 2031 by a new phone."))
    }

    func testOtherLanguages() {
        XCTAssertEqual(code(text: "Tu código de verificación es 482913. No lo compartas.")?.code, "482913")
        XCTAssertEqual(code(text: "Ihr Bestätigungscode lautet 482913")?.code, "482913")
        XCTAssertEqual(code(text: "Votre code de vérification est 482913")?.code, "482913")
        XCTAssertEqual(code(text: "Kod pengesahan anda ialah 482913")?.code, "482913")
        XCTAssertEqual(code(text: "您的验证码是482913，5分钟内有效。")?.code, "482913")
        XCTAssertEqual(code(text: "認証コード: 482913")?.code, "482913")
        XCTAssertEqual(code(text: "Код подтверждения: 482913")?.code, "482913")
    }

    func testLooseWordingIsWeak() {
        let found = code(text: "To finish signing in, enter 482913 on the sign-in page. This code expires soon.")
        XCTAssertEqual(found, MailCode(code: "482913", shown: "482913", sure: .weak))
    }

    func testBareCodeLineWithoutSignInWordsIsWeak() {
        XCTAssertEqual(code(text: "Your code is 482913")?.sure, .weak)
    }

    func testWrappedLabel() {
        XCTAssertEqual(code(text: "Hello, here is your one-time\ncode: 482913")?.code, "482913")
    }

    // MARK: Traps

    func testNoCodeWordMeansNoCode() {
        XCTAssertNil(code(subject: "Room change", text: "The meeting moved to room 482913 on floor 4."))
        XCTAssertNil(code(text: "Welcome to Fernhill 2026! Your security settings were updated."))
    }

    func testOrderNumbersAndPrices() {
        XCTAssertNil(code(subject: "Receipt from Fernhill", text: """
            Order #482913
            Order number: 5512094
            Total: $1299.00
            Amount 4829 USD
            Paid with card ending 4242
            """))
        XCTAssertNil(code(text: "Your promo code SAVE20 gives 20% off. Order 482913, total 1299 USD."))
        XCTAssertNil(code(text: "Use code 482913 at checkout for 20% off your next order."))
    }

    func testOrderNumberAloneUnderItsLabel() {
        XCTAssertNil(code(subject: "Your code and your order", text: "Thanks for shopping.\n\nOrder number\n482913\n"))
    }

    func testPhoneNumbers() {
        XCTAssertNil(code(text: "We sent a verification code to your phone ending 0134. No luck? Call 5550134 or +60 12-345 6789."))
        XCTAssertNil(code(text: "Security code not arriving? Phone 1800 123 456 or text 415 555 0134."))
    }

    func testPostcodesAndDates() {
        XCTAssertNil(code(text: "Enter your security code in the app. Fernhill Sdn Bhd, 50450 Kuala Lumpur"))
        XCTAssertNil(code(text: "Security code requested on 21/12/2026 at 10:30. Reference 20261221. Valid 2026-12-21."))
    }

    func testAddressRightAfterACodeWord() {
        XCTAssertNil(code(text: "Enter your security code at Fernhill Kuala Lumpur 50450"))
        XCTAssertNil(code(text: "Enter your security code in the app Fernhill Pvt Ltd Bengaluru 560001"))
        XCTAssertEqual(code(text: "Your sign-in code for your Fernhill account is 482913")?.code, "482913")
    }

    func testNumberCodeInANewsletterIsAShopCode() {
        let text = "Members only: your exclusive code is 482913. Sign in to your account to use it."
        let list = Sample.mail(subject: "A gift for you", text: text, headers: [("List-Unsubscribe", "<https://news.fernhill.example/u/abc>")])
        XCTAssertNil(MailSigns.code(in: list))
        // A clear phrase still counts, list headers or not.
        let clear = Sample.mail(subject: "Your code", text: "Your verification code is 482913.", headers: [("List-Id", "<auth.fernhill.example>")])
        XCTAssertEqual(MailSigns.code(in: clear)?.code, "482913")
    }

    func testNumbersInsideLinks() {
        XCTAssertNil(code(text: "Click to confirm your sign-in code:\nhttps://fernhill.example/verify?code=482913&id=77812345\nMail help-482913@fernhill.example for help."))
    }

    func testOtherKindsOfCode() {
        XCTAssertNil(code(text: "The door code is 4829 for your stay. Check-in is at 3 pm."))
        XCTAssertNil(code(text: "Your booking code is 482913. Flight HA 482 departs 21 Dec."))
        XCTAssertNil(code(text: "Zip code 94103, area code 415, tracking code 1Z999AA10123456784."))
        XCTAssertNil(code(text: "Dial-in access code: 4829137# to join the meeting."))
    }

    func testUnitsAndCounts() {
        XCTAssertNil(code(text: "Your verification code expires in 3600 seconds. You have 12000 points."))
    }

    func testNeverCrashesOnOddInput() {
        let odd = ["", " ", "\n\n\n", "code", "code:", "0", String(repeating: "9", count: 5000), "code \u{0}\u{FFFF} 1234",
                   "verification code " + String(repeating: "1 ", count: 3000), "👩‍👩‍👧 code 4829 👩‍👩‍👧", "code\r\n\r\n482913\r\n"]
        for text in odd {
            _ = code(subject: text, text: text, html: text)
        }
    }
}
