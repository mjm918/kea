import Foundation

extension MailProvider {
    /// Every provider we know by name. `check` and `source` say where each one's servers came from.
    public static let all: [MailProvider] = [gmail, outlook, microsoft365, iCloud, yahoo, aol, fastmail, zoho, gmx, gmxNet, mailCom, proton]

    public static let gmail = MailProvider(
        id: "gmail", name: "Gmail",
        domains: ["gmail.com", "googlemail.com"],
        imap: Server("imap.gmail.com", 993, .tls),
        smtp: Server("smtp.gmail.com", 465, .tls),
        smtpOther: Server("smtp.gmail.com", 587, .startTLS),
        signIn: [.appPassword, .oauthGoogle],
        helpURL: "https://support.google.com/accounts/answer/185833",
        makePasswordURL: "https://myaccount.google.com/apppasswords",
        note: "An app password needs 2-Step Verification turned on for the Google account.",
        source: "https://developers.google.com/workspace/gmail/imap/imap-smtp",
        check: .officialPage
    )

    /// Outlook.com, Hotmail, Live and MSN. Microsoft only takes its own sign-in page here: passwords
    /// and app passwords no longer work for IMAP and SMTP.
    public static let outlook = MailProvider(
        id: "outlook", name: "Outlook",
        domains: ["outlook.com", "hotmail.com", "live.com", "msn.com",
                  "outlook.co.uk", "outlook.fr", "outlook.de", "outlook.es", "outlook.it", "outlook.jp", "outlook.com.au",
                  "hotmail.co.uk", "hotmail.fr", "hotmail.de", "hotmail.it", "hotmail.es",
                  "live.co.uk", "live.fr", "live.de", "live.it", "live.nl", "live.com.au"],
        imap: Server("outlook.office365.com", 993, .tls),
        smtp: Server("smtp-mail.outlook.com", 587, .startTLS),
        signIn: [.oauthMicrosoft],
        helpURL: "https://support.microsoft.com/en-us/office/pop-imap-and-smtp-settings-for-outlook-com-d088b986-291d-42b8-9564-9c414e2aa040",
        note: "IMAP has to be turned on in the Outlook.com settings first.",
        source: "https://support.microsoft.com/en-us/office/pop-imap-and-smtp-settings-for-outlook-com-d088b986-291d-42b8-9564-9c414e2aa040",
        check: .officialPage
    )

    /// Work and school mail at Microsoft 365. It has no address endings of its own, so `guess`
    /// never picks it: the person chooses it by hand.
    public static let microsoft365 = MailProvider(
        id: "microsoft365", name: "Microsoft 365",
        domains: [],
        imap: Server("outlook.office365.com", 993, .tls),
        smtp: Server("smtp.office365.com", 587, .startTLS),
        signIn: [.oauthMicrosoft],
        helpURL: "https://learn.microsoft.com/en-us/exchange/clients-and-mobile-in-exchange-online/pop3-and-imap4/pop3-and-imap4",
        note: "The company's admin can turn IMAP or sending off. Ask them when sign-in works but mail does not.",
        source: "https://learn.microsoft.com/en-us/exchange/clients-and-mobile-in-exchange-online/pop3-and-imap4/pop3-and-imap4",
        check: .officialPage
    )

    public static let iCloud = MailProvider(
        id: "icloud", name: "iCloud Mail",
        domains: ["icloud.com", "me.com", "mac.com"],
        imap: Server("imap.mail.me.com", 993, .tls),
        smtp: Server("smtp.mail.me.com", 587, .startTLS),
        signIn: [.appPassword],
        helpURL: "https://support.apple.com/en-us/102654",
        makePasswordURL: "https://account.apple.com",
        note: "Make an app-specific password under Sign-In and Security. The Apple Account password is refused.",
        source: "https://support.apple.com/en-us/102525",
        check: .officialPage
    )

    public static let yahoo = MailProvider(
        id: "yahoo", name: "Yahoo Mail",
        domains: ["yahoo.com", "ymail.com", "rocketmail.com", "yahoo.co.uk", "yahoo.fr", "yahoo.de", "yahoo.it",
                  "yahoo.es", "yahoo.ca", "yahoo.com.au", "yahoo.co.in", "yahoo.in", "yahoo.com.br", "yahoo.com.mx"],
        imap: Server("imap.mail.yahoo.com", 993, .tls),
        smtp: Server("smtp.mail.yahoo.com", 465, .tls),
        smtpOther: Server("smtp.mail.yahoo.com", 587, .startTLS),
        signIn: [.appPassword],
        helpURL: "https://help.yahoo.com/kb/SLN15241.html",
        makePasswordURL: "https://login.yahoo.com/account/security",
        note: "Make an app password under Account security. The normal password is refused.",
        source: "https://help.yahoo.com/kb/SLN4075.html",
        check: .officialPage
    )

    /// AOL's help pages could not be read, so nothing here comes from an official page. The servers
    /// did answer at these names and ports (checked 2026-12-22), and they offer a password sign-in.
    public static let aol = MailProvider(
        id: "aol", name: "AOL Mail",
        domains: ["aol.com", "aim.com"],
        imap: Server("imap.aol.com", 993, .tls),
        smtp: Server("smtp.aol.com", 465, .tls),
        smtpOther: Server("smtp.aol.com", 587, .startTLS),
        signIn: [.appPassword],
        helpURL: "https://help.aol.com/articles/Create-and-manage-app-password",
        check: .serverAnswered
    )

    public static let fastmail = MailProvider(
        id: "fastmail", name: "Fastmail",
        domains: ["fastmail.com", "fastmail.fm"],
        imap: Server("imap.fastmail.com", 993, .tls),
        smtp: Server("smtp.fastmail.com", 465, .tls),
        smtpOther: Server("smtp.fastmail.com", 587, .startTLS),
        signIn: [.appPassword, .oauthFastmail],
        helpURL: "https://www.fastmail.com/help/articles/360058752854",
        makePasswordURL: "https://app.fastmail.com/settings/security",
        note: "Make an app password under Connected apps & API tokens. The normal password is refused.",
        source: "https://www.fastmail.com/help/articles/1500000278342",
        check: .officialPage
    )

    public static let zoho = MailProvider(
        id: "zoho", name: "Zoho Mail",
        domains: ["zoho.com", "zohomail.com"],
        imap: Server("imap.zoho.com", 993, .tls),
        smtp: Server("smtp.zoho.com", 465, .tls),
        smtpOther: Server("smtp.zoho.com", 587, .startTLS),
        signIn: [.password, .appPassword],
        helpURL: "https://www.zoho.com/mail/help/adminconsole/two-factor-authentication.html",
        makePasswordURL: "https://accounts.zoho.com/home#security/app_password",
        note: "With two-step sign-in on, use an app password. Paid company addresses use imappro.zoho.com and smtppro.zoho.com.",
        source: "https://www.zoho.com/mail/help/imap-access.html",
        check: .officialPage
    )

    /// GMX's page gives the servers but says nothing about which password to use.
    public static let gmx = MailProvider(
        id: "gmx", name: "GMX",
        domains: ["gmx.com"],
        imap: Server("imap.gmx.com", 993, .tls),
        smtp: Server("mail.gmx.com", 587, .startTLS),
        smtpOther: Server("mail.gmx.com", 465, .tls),
        signIn: [.password],
        helpURL: "https://support.gmx.com/pop-imap/imap/server.html",
        source: "https://support.gmx.com/pop-imap/imap/server.html",
        check: .officialPage
    )

    /// GMX's German-language addresses use other servers than gmx.com. No official page was read for
    /// them; the servers did answer at these names and ports (checked 2026-12-22).
    public static let gmxNet = MailProvider(
        id: "gmx-net", name: "GMX",
        domains: ["gmx.net", "gmx.de", "gmx.at", "gmx.ch"],
        imap: Server("imap.gmx.net", 993, .tls),
        smtp: Server("mail.gmx.net", 587, .startTLS),
        smtpOther: Server("mail.gmx.net", 465, .tls),
        signIn: [.password],
        helpURL: "https://support.gmx.com/pop-imap/imap/server.html",
        check: .serverAnswered
    )

    /// mail.com's page gives the servers but says nothing about which password to use.
    public static let mailCom = MailProvider(
        id: "mailcom", name: "mail.com",
        domains: ["mail.com"],
        imap: Server("imap.mail.com", 993, .tls),
        smtp: Server("smtp.mail.com", 587, .startTLS),
        smtpOther: Server("smtp.mail.com", 465, .tls),
        signIn: [.password],
        helpURL: "https://support.mail.com/premium/imap/server.html",
        source: "https://support.mail.com/premium/imap/server.html",
        check: .officialPage
    )

    /// Proton Mail only works through its Bridge app, which runs mail servers on this Mac.
    /// Proton's pages do not give Bridge's ports or security mode, so these are Bridge's usual
    /// defaults and are not checked. Bridge shows the real values in its own window.
    public static let proton = MailProvider(
        id: "proton", name: "Proton Mail",
        domains: ["proton.me", "protonmail.com", "protonmail.ch", "pm.me"],
        imap: Server("127.0.0.1", 1143, .startTLS),
        smtp: Server("127.0.0.1", 1025, .startTLS),
        signIn: [.appPassword],
        helpURL: "https://proton.me/support/imap-smtp-and-pop3-setup",
        note: "Needs the Proton Mail Bridge app running on this Mac, and a paid Proton plan. Use the password Bridge shows, not the Proton password.",
        check: .none
    )
}
