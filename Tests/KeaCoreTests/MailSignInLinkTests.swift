import XCTest
@testable import KeaCore

final class MailSignInLinkTests: XCTestCase {
    private let magic = """
        <html><body>
        <table><tr><td><a href="https://fernhill.example/"><img src="https://cdn.fernhill.example/logo.png" alt="Fernhill"></a></td>
        <td><a href="https://fernhill.example/login">Log in</a></td></tr></table>
        <p>Hi Sam, click the button below to sign in to Fernhill. This link expires in 15 minutes.</p>
        <table role="presentation"><tr><td bgcolor="#1a56db" style="border-radius:6px">
          <A HREF="https://app.fernhill.example/auth/magic?token=abc123&amp;next=%2Fhome" style="display:inline-block;padding:12px 24px;color:#ffffff;text-decoration:none">Sign in to
          Fernhill</A></td></tr></table>
        <p>If the button doesn't work, copy this link:
          <a href="https://app.fernhill.example/auth/magic?token=abc123&amp;next=%2Fhome">https://app.fernhill.example/auth/magic?token=abc123&amp;next=%2Fhome</a></p>
        <p style="font-size:11px;color:#888">&copy; 2026 Fernhill Inc. <a href="https://fernhill.example/login">Log in</a> &middot;
          <a href="https://fernhill.example/help">Help</a> &middot; <a href="https://fernhill.example/privacy">Privacy</a></p>
        </body></html>
        """

    func testPicksTheMainButtonNotHeaderOrFooterLinks() {
        let found = MailSigns.signInLink(in: Sample.mail(subject: "Sign in to Fernhill", html: magic))
        XCTAssertEqual(found?.url.absoluteString, "https://app.fernhill.example/auth/magic?token=abc123&next=%2Fhome")
        XCTAssertEqual(found?.label, "Sign in to Fernhill")
    }

    func testButtonStillWinsWithAPlainSubject() {
        let found = MailSigns.signInLink(in: Sample.mail(subject: "Your link", html: magic))
        XCTAssertEqual(found?.url.host, "app.fernhill.example")
    }

    func testVerifyEmailButton() {
        let html = """
            <p>Welcome to Fernhill! Please confirm that this is your address.</p>
            <a class="btn btn-primary" href="https://fernhill.example/verify/9f8e7d">Verify your email</a>
            <p>If you did not sign up, ignore this message.</p>
            """
        let found = MailSigns.signInLink(in: Sample.mail(subject: "Confirm your Fernhill account", html: html))
        XCTAssertEqual(found, MailSignInLink(url: URL(string: "https://fernhill.example/verify/9f8e7d")!, label: "Verify your email"))
    }

    func testPlainHttpIsRefused() {
        let html = #"<p>Click the button to sign in. The link expires in 10 minutes.</p><a style="padding:10px" href="http://fernhill.example/magic?t=1">Sign in</a>"#
        XCTAssertNil(MailSigns.signInLink(in: Sample.mail(subject: "Sign in to Fernhill", html: html)))
    }

    func testJavascriptAndDataLinksAreRefused() {
        let html = #"<p>Sign in below. This link expires in 10 minutes.</p><a style="padding:10px" href="javascript:alert(1)">Sign in</a><a style="padding:10px" href="data:text/html,x">Log in</a>"#
        XCTAssertNil(MailSigns.signInLink(in: Sample.mail(subject: "Sign in to Fernhill", html: html)))
    }

    func testNewsletterWithALogInLinkIsNotASignInMail() {
        let html = """
            <p><a href="https://news.fernhill.example/login" style="padding:8px 12px;background:#222">Log in</a></p>
            <h1>This week at Fernhill</h1><p>Five stories you may have missed.</p>
            <p><a href="https://news.fernhill.example/u/abc">Unsubscribe</a></p>
            """
        let facts = Sample.mail(subject: "This week at Fernhill", html: html,
                                headers: [("List-Unsubscribe", "<https://news.fernhill.example/u/abc>")])
        XCTAssertNil(MailSigns.signInLink(in: facts))
    }

    func testShippingMailWithHeaderLogInLinkIsNotASignInMail() {
        let html = """
            <p><a href="https://shop.fernhill.example/">Home</a> | <a href="https://shop.fernhill.example/login">Log in</a></p>
            <p>Your parcel is on its way. Click the button to follow it.</p>
            <a href="https://shop.fernhill.example/track/1" style="padding:12px;background:#0a0">Track parcel</a>
            """
        XCTAssertNil(MailSigns.signInLink(in: Sample.mail(subject: "Your order has shipped", html: html)))
    }

    func testPasswordResetIsNotSignIn() {
        let html = #"<p>Click the button to choose a new password. The link expires in 1 hour.</p><a style="padding:10px" href="https://fernhill.example/reset/abc">Reset password</a>"#
        XCTAssertNil(MailSigns.signInLink(in: Sample.mail(subject: "Reset your Fernhill password", html: html)))
    }

    func testLinkOnlyInTheSmallPrintIsRefused() {
        let html = """
            <p>Your weekly sign-in report is ready.</p>
            <p style="font-size:10px">You are receiving this because you have an account. <a href="https://fernhill.example/login">Log in</a></p>
            """
        XCTAssertNil(MailSigns.signInLink(in: Sample.mail(subject: "Your sign-in report", html: html)))
    }

    func testPlainTextMagicLink() {
        let text = """
            Hi Sam,

            Click the link below to sign in to Fernhill:

            https://app.fernhill.example/auth/magic?token=abc123.

            This link expires in 15 minutes. If you didn't request it, ignore this email.
            """
        let found = MailSigns.signInLink(in: Sample.mail(subject: "Your Fernhill sign-in link", text: text))
        XCTAssertEqual(found?.url.absoluteString, "https://app.fernhill.example/auth/magic?token=abc123")
        XCTAssertEqual(found?.label, "Sign in")
    }

    func testPlainTextWithManyLinksIsRefused() {
        let text = """
            Sign in to see more: https://fernhill.example/a
            Story one https://fernhill.example/1
            Story two https://fernhill.example/2
            Story three https://fernhill.example/3
            """
        XCTAssertNil(MailSigns.signInLink(in: Sample.mail(subject: "Sign in for more stories", text: text)))
    }

    func testOddInputGivesNil() {
        for html in ["", "<a", "<a href=", "<a href=\"https://x.example", "<a href='https://x.example'>", "</a></a>", "<a href=https://>Sign in</a>"] {
            _ = MailSigns.signInLink(in: Sample.mail(subject: "Sign in", html: html))
        }
        XCTAssertNil(MailSigns.signInLink(in: Sample.mail(subject: "Sign in", html: "<a href=https://>Sign in</a>")))
    }
}
