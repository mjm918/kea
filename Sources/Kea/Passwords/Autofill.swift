import AppKit
import KeaCore
import SwiftUI
import WebKit

/// Filling in sign-ins, codes, cards and addresses from the vault, making strong passwords, signing in with passkeys,
/// and offering to save a sign-in, a card or an address.
@MainActor
enum Autofill {
    /// Pages where "Unlock Passwords…" was offered already, so it shows once a page.
    private static var askedToUnlock: [String: String] = [:]
    /// What the last offer would do, by entry, for test runs.
    static var lastOfferRuns: [() -> Void] = []
    /// The last box that asked for a code. A code that comes by mail a moment later is offered there.
    private static var codeAsk: (tab: String, url: String, point: CGPoint, at: Date)?

    /// A sign-in code just came by mail from this sender's site.
    static func codeArrived(from domain: String) {
        guard let ask = codeAsk, Date().timeIntervalSince(ask.at) < 10 * 60 else { return }
        let browser = AppModel.shared.browser
        guard !browser.inMail, let tab = browser.tab, tab.id == ask.tab, let url = tab.webView.url, url.absoluteString == ask.url,
              let host = url.host, PublicSuffix.sameSite(domain, host) else { return }
        // The menu opens by itself only while you are still in the page's code box. Anywhere else it would
        // get in the way of what you are typing, so a short note says the code is ready.
        if tab.pageFocused, browser.window?.isKeyWindow == true || ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1" {
            offer(in: tab, at: ask.point, kind: "otp")
        } else {
            AppModel.shared.toast("The sign-in code for \(PublicSuffix.registrableDomain(of: host)) came by mail. Click the code box to fill it in.")
        }
    }

    static func isLocal(_ host: String) -> Bool { host == "localhost" || host == "127.0.0.1" || host.hasSuffix(".localhost") }

    /// A sign-in, code, card or address box got focus. Kea offers what fits, in a menu under it.
    /// `user` is the account a page with only a password box says it is asking about, when it says.
    static func offer(in tab: WebTab, at point: CGPoint, kind: String, user: String = "") {
        guard let url = tab.webView.url, let host = url.host?.lowercased(), url.scheme == "https" || isLocal(host) else { return }
        let vault = Vault.shared
        vault.start()
        var entries: [(title: String, symbol: String, run: () -> Void)] = []
        let site = Vault.site(of: host) ?? host
        let desk = tab.desk

        if kind == "new" || kind == "newname" {
            let made = PasswordGenerator.make()
            entries.append(("Use Strong Password  \(made)", "wand.and.stars", { [weak tab] in
                guard let tab else { return }
                Task { await fill(tab, mode: "new", ["password": made], site: host) }
            }))
        }
        // A code that came by mail in the last few minutes, from this same site. It needs no vault.
        if kind == "otp" {
            codeAsk = (tab.id, url.absoluteString, point, Date())
            for row in MailBrowserTies.codes(for: host) {
                entries.append((MailBrowserTies.codeTitle(row), "envelope.fill", { [weak tab] in
                    guard let tab else { return }
                    Task {
                        await fill(tab, mode: "code", ["code": row.code], site: host)
                        MailBrowserTies.used(row)
                    }
                }))
            }
        }
        switch vault.state {
        case .none:
            // Sign-ins saved before the vault existed: they fill again once the vault is made.
            guard ["username", "password"].contains(kind), vault.hasLegacy, askedToUnlock[tab.id] != url.absoluteString else { break }
            askedToUnlock[tab.id] = url.absoluteString
            entries.append(("Set Up Passwords to Fill This…", "lock.shield.fill", { [weak tab] in
                Task {
                    guard await VaultPrompt.ready(reason: "Your saved passwords move into a vault locked with a master password."), let tab else { return }
                    offer(in: tab, at: point, kind: kind, user: user)
                }
            }))
        case .locked:
            guard ["username", "password", "otp", "card", "address"].contains(kind), askedToUnlock[tab.id] != url.absoluteString else { break }
            askedToUnlock[tab.id] = url.absoluteString
            let what = kind == "card" ? "your card" : kind == "address" ? "your address" : "your sign-in for \(site)"
            entries.append(("Unlock Passwords…", "lock.fill", { [weak tab] in
                Task {
                    guard await VaultPrompt.ready(reason: "Unlock to fill in \(what)."), let tab else { return }
                    offer(in: tab, at: point, kind: kind, user: user)
                }
            }))
        case .unlocked:
            var logins = vault.logins(for: host, in: desk, anyDesk: false)
            // The second step of a sign-in in two steps: only the sign-ins of the account it is asking about,
            // from the page itself or from the name typed on the step before.
            if kind == "password" {
                let who = user.isEmpty ? (recentName(in: tab, host: host) ?? "") : user
                let theirs = logins.filter { !who.isEmpty && $0.username.caseInsensitiveCompare(who) == .orderedSame }
                if !theirs.isEmpty { logins = theirs }
            }
            switch kind {
            case "otp":
                for item in logins {
                    guard let setup = TOTP.setup(item.totp) else { continue }
                    let code = TOTP.code(setup)
                    entries.append(("Code for \(item.username.isEmpty ? item.name : item.username)  \(code.prefix(3)) \(code.dropFirst(3))", "clock.badge.checkmark", { [weak tab] in
                        guard let tab else { return }
                        Task { await fill(tab, mode: "code", ["code": TOTP.code(setup)], site: host) }
                    }))
                }
            case "card":
                for card in vault.cards(in: desk) {
                    entries.append(("\(card.name)  •••• \(card.number.filter(\.isNumber).suffix(4))", "creditcard.fill", { [weak tab] in
                        guard let tab else { return }
                        Task {
                            await fill(tab, mode: "card", ["holder": card.cardholder, "number": card.number.filter(\.isNumber),
                                                           "month": card.expiryMonth, "year": card.expiryYear, "csc": card.code], site: host)
                        }
                    }))
                }
            case "address":
                for address in vault.addresses(in: desk) {
                    let who = address.fullName.isEmpty ? address.name : address.fullName
                    let title = [who, address.addressSummary].filter { !$0.isEmpty }.joined(separator: "  ·  ")
                    entries.append((title.isEmpty ? "Address" : title, "house.fill", { [weak tab] in
                        guard let tab else { return }
                        Task { await fill(tab, mode: "address", values(of: address), site: host) }
                    }))
                }
            default:
                // A sign-in the page asked passkeys for, quietly: they come first.
                for passkey in Passkeys.shared.choices(for: tab) {
                    entries.append(("Passkey  \(passkey.username.isEmpty ? passkey.displayName : passkey.username)", "person.badge.key.fill", { [weak tab] in
                        guard let tab else { return }
                        Passkeys.shared.pick(passkey, for: tab)
                    }))
                }
                for item in logins {
                    let title = item.username.isEmpty ? "Password for \(item.name)" : item.username
                    entries.append((item.sites.contains(site) ? title : "\(title)  (\(item.sites.first ?? ""))", "key.fill", { [weak tab] in
                        guard let tab else { return }
                        Task {
                            noteName(item.username, in: tab, host: host)
                            await fill(tab, mode: "login", ["username": item.username, "password": item.password], site: host)
                            // As Bitwarden does: the two-factor code waits on the clipboard for the next page.
                            if let setup = TOTP.setup(item.totp) { Vault.shared.copy(TOTP.code(setup), "the 2FA code") }
                        }
                    }))
                }
            }
        }
        guard !entries.isEmpty else { return }
        // Test runs note the offer instead of opening a menu, which would wait for a click.
        if ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1" {
            vault.lastOffer = entries.map(\.title).joined(separator: " | ")
            lastOfferRuns = entries.map(\.run)
            return
        }
        let menu = NSMenu()
        for entry in entries {
            let item = BlockMenuItem(entry.title, key: "") { entry.run() }
            item.image = NSImage(systemSymbolName: entry.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(BlockMenuItem("Passwords…", key: "") { (NSApp.delegate as? AppDelegate)?.showSettings(pane: "passwords") })
        let view = tab.webView
        let y = view.isFlipped ? point.y + 4 : view.bounds.height - point.y - 4
        menu.popUp(positioning: nil, at: NSPoint(x: point.x, y: y), in: view)
    }

    /// What an address fills in, by the names the fill script uses.
    static func values(of address: VaultItem) -> [String: String] {
        let lines = address.streetLines
        return ["name": address.fullName, "given": address.givenName, "family": address.familyName, "org": address.organization,
                "street": lines.joined(separator: "\n"), "line1": lines.first ?? "", "line2": lines.dropFirst().first ?? "",
                "line3": lines.dropFirst(2).joined(separator: ", "), "city": address.city, "region": address.region,
                "postcode": address.postcode, "country": address.country, "countryCode": countryCode(address.country) ?? "",
                "phone": address.phone, "email": address.email]
    }

    /// "MY" for "Malaysia", in English or the Mac's language. A two-letter code stays as it is.
    static func countryCode(_ country: String) -> String? {
        let text = country.trimmingCharacters(in: .whitespaces)
        if text.count == 2, text.allSatisfy(\.isLetter) { return text.uppercased() }
        let wanted = text.lowercased()
        guard !wanted.isEmpty else { return nil }
        let languages = [Locale(identifier: "en_US"), Locale.current]
        for region in Locale.Region.isoRegions where region.identifier.count == 2 {
            if languages.contains(where: { $0.localizedString(forRegionCode: region.identifier)?.lowercased() == wanted }) { return region.identifier }
        }
        return nil
    }

    /// Fills the form that has focus, the way typing would. Checks the page is still on the same site first.
    /// `site` is the host the values were chosen for: if the page has moved to another owner since, nothing is filled.
    static func fill(_ tab: WebTab, mode: String, _ values: [String: String], site: String) async {
        guard let url = tab.webView.url, let host = url.host?.lowercased(), url.scheme == "https" || isLocal(host) else { return }
        guard Vault.base(of: host) == Vault.base(of: site) else {
            AppModel.shared.toast("The page moved to \(host), so Kea didn’t fill in what was meant for \(site)")
            return
        }
        var arguments: [String: Any] = ["mode": mode]
        for key in fillKeys { arguments[key] = values[key] ?? "" }
        _ = await tab.webView.run(partsScript + fillScript, arguments)
        Vault.shared.used()
    }

    private static let fillKeys = ["username", "password", "code", "holder", "number", "month", "year", "csc",
                                   "name", "given", "family", "org", "street", "line1", "line2", "line3", "city", "region",
                                   "postcode", "country", "countryCode", "phone", "email"]

    // MARK: Whose sign-in it is

    /// The account name last typed or filled in on a tab, and for which owner's sites. A sign-in in two steps asks
    /// for the name on one page and the password on the next, where the name is no longer in a box.
    private static var names: [String: (owner: String, name: String, at: Date)] = [:]

    static func noteName(_ name: String, in tab: WebTab, host: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        names[tab.id] = (Vault.base(of: host), name, Date())
    }

    /// That name, while the tab is still on the same owner's sites and it is no more than ten minutes old.
    static func recentName(in tab: WebTab, host: String) -> String? {
        guard let kept = names[tab.id], kept.owner == Vault.base(of: host), Date().timeIntervalSince(kept.at) < 600 else { return nil }
        return kept.name
    }

    /// The page sent the name alone: the first of two steps.
    static func capturedName(in tab: WebTab, username: String) {
        guard let url = tab.webView.url, let host = url.host?.lowercased(), url.scheme == "https" || isLocal(host) else { return }
        noteName(username, in: tab, host: host)
    }

    /// The saved sign-in a new password belongs to: the one with this name. With no name (the page gave none and
    /// none was typed before), the site's only sign-in, as there is nobody else it could be.
    static func known(for site: String, username: String, in vault: Vault) -> VaultItem? {
        let logins = vault.logins(for: site)
        if let same = logins.first(where: { $0.username.caseInsensitiveCompare(username) == .orderedSame }) { return same }
        return username.isEmpty && logins.count == 1 ? logins.first : nil
    }

    // MARK: Saving a sign-in

    /// The page sent a name and password as you signed in. Kea offers to save them, unless it has them already.
    static func captured(in tab: WebTab, username: String, password: String) {
        guard !password.isEmpty, let url = tab.webView.url, let host = url.host?.lowercased(),
              url.scheme == "https" || isLocal(host), !tab.desk.isGhost || Vault.shared.state == .unlocked else { return }
        let site = Vault.site(of: host) ?? host
        let vault = Vault.shared
        // A page with only a password box: the name is the one typed or filled in on the step before.
        var username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if username.isEmpty { username = recentName(in: tab, host: host) ?? "" }
        var update = false
        if vault.state == .unlocked {
            if vault.contents.neverSave.contains(site) { return }
            if let known = known(for: host, username: username, in: vault) {
                if known.password == password { return }
                update = true
                username = known.username
            }
        }
        if SaveOffer.shared.never.contains(site) { return }
        withAnimation(.snappy) {
            SaveOffer.shared.pending = .init(tabID: tab.id, site: site, url: url.absoluteString, username: username, password: password, update: update)
        }
        SaveOffer.shared.expire()
    }

    // MARK: Saving a card or an address

    /// A form with a card or an address was sent. Kea offers to keep it for this desk, unless it has it already.
    static func capturedWallet(in tab: WebTab, _ body: [String: Any]) {
        guard AppModel.shared.settings.vaultOfferWallet, !tab.desk.isGhost, let url = tab.webView.url, let host = url.host?.lowercased(),
              url.scheme == "https" || isLocal(host) else { return }
        let site = Vault.site(of: host) ?? host
        var items: [VaultItem] = []
        if let card = (body["card"] as? [String: Any]).flatMap(Self.card(from:)) { items.append(card) }
        if let address = (body["address"] as? [String: Any]).flatMap(Self.address(from:)) { items.append(address) }
        for i in items.indices { items[i].desk = tab.desk.id }
        if Vault.shared.state == .unlocked { items.removeAll { Vault.shared.hasLike($0) } }
        // A card and an address sent together: one offer, then the other.
        let offers = items.map { SaveOffer.Pending(tabID: tab.id, site: site, url: url.absoluteString, username: "", password: "", update: false, wallet: $0) }
        guard let first = offers.first else { return }
        SaveOffer.shared.queue = Array(offers.dropFirst())
        withAnimation(.snappy) { SaveOffer.shared.pending = first }
        SaveOffer.shared.expire()
    }

    static func card(from fields: [String: Any]) -> VaultItem? {
        let text = { (key: String) in (fields[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let digits = text("number").filter(\.isNumber)
        guard (13...19).contains(digits.count), luhn(digits) else { return nil }
        var item = VaultItem(kind: .card, name: brand(of: digits))
        item.cardholder = text("name")
        item.number = digits
        var month = text("month"), year = text("year")
        // "04/27" or "04 / 2027" in one box.
        let both = text("exp")
        if month.isEmpty, !both.isEmpty {
            let parts = both.split(whereSeparator: { !$0.isNumber }).map(String.init)
            if parts.count >= 2 { month = parts[0]; year = parts[1] }
        }
        if let m = Int(month), (1...12).contains(m) { item.expiryMonth = String(format: "%02d", m) }
        if let y = Int(year) { item.expiryYear = y < 100 ? String(2000 + y) : String(y) }
        return item
    }

    static func address(from fields: [String: Any]) -> VaultItem? {
        let text = { (key: String) in (fields[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        var lines = text("street").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.isEmpty { lines = [text("line1"), text("line2"), text("line3")] }
        lines = lines.filter { !$0.isEmpty }
        guard !lines.isEmpty, !text("city").isEmpty || !text("postcode").isEmpty else { return nil }
        var item = VaultItem(kind: .address, name: "")
        item.givenName = text("given")
        item.familyName = text("family")
        if item.givenName.isEmpty, item.familyName.isEmpty, !text("name").isEmpty {
            let parts = text("name").split(separator: " ", maxSplits: 1).map(String.init)
            item.givenName = parts[0]
            item.familyName = parts.count > 1 ? parts[1] : ""
        }
        item.organization = text("org")
        item.street = lines.joined(separator: "\n")
        item.city = text("city")
        item.region = text("region")
        item.postcode = text("postcode")
        item.country = text("country")
        item.phone = text("phone")
        item.email = text("email")
        item.name = item.fullName.isEmpty ? (lines.first ?? "Address") : item.fullName
        return item
    }

    static func luhn(_ digits: String) -> Bool {
        var sum = 0
        for (i, c) in digits.reversed().enumerated() {
            guard var n = c.wholeNumberValue else { return false }
            if i % 2 == 1 { n *= 2; if n > 9 { n -= 9 } }
            sum += n
        }
        return sum % 10 == 0
    }

    static func brand(of digits: String) -> String {
        let two = Int(digits.prefix(2)) ?? 0, four = Int(digits.prefix(4)) ?? 0
        if digits.hasPrefix("4") { return "Visa" }
        if (51...55).contains(two) || (2221...2720).contains(four) { return "Mastercard" }
        if two == 34 || two == 37 { return "American Express" }
        if digits.hasPrefix("6011") || digits.hasPrefix("65") { return "Discover" }
        if two == 35 { return "JCB" }
        if two == 62 { return "UnionPay" }
        return "Card"
    }

    // MARK: Page scripts

    /// What a box is for, shared by the scripts that fill and the one that watches: `addressPart` and `cardPart`.
    static let partsScript = """
        const shown = i => i.offsetWidth > 0 || i.offsetHeight > 0;
        const words = i => ((i.name || '') + ' ' + (i.id || '') + ' ' + (i.getAttribute('autocomplete') || '') + ' ' + (i.placeholder || '') + ' ' + (i.getAttribute('aria-label') || '')).toLowerCase();
        const labelOf = i => {
          let t = '';
          if (i.id) { try { const l = document.querySelector('label[for="' + CSS.escape(i.id) + '"]'); if (l) t += ' ' + l.textContent; } catch (e) {} }
          const around = i.closest && i.closest('label');
          if (around) t += ' ' + around.textContent;
          return t.toLowerCase().slice(0, 160);
        };
        const AC = {'name': 'name', 'given-name': 'given', 'family-name': 'family', 'organization': 'org', 'street-address': 'street',
          'address-line1': 'line1', 'address-line2': 'line2', 'address-line3': 'line3', 'address-level1': 'region', 'address-level2': 'city',
          'postal-code': 'postcode', 'country': 'country', 'country-name': 'country', 'tel': 'phone', 'tel-national': 'phone', 'email': 'email'};
        const addressPart = el => {
          const tag = el && el.tagName;
          if (tag !== 'INPUT' && tag !== 'SELECT' && tag !== 'TEXTAREA') return null;
          if (tag === 'INPUT' && !['text', 'email', 'tel', 'search', ''].includes(el.type)) return null;
          const tokens = (el.getAttribute('autocomplete') || '').toLowerCase().split(/\\s+/).filter(Boolean);
          for (const t of tokens.slice().reverse()) if (Object.prototype.hasOwnProperty.call(AC, t)) return AC[t];
          if (tokens.some(t => t.startsWith('cc-') || t === 'username' || t.endsWith('password') || t === 'one-time-code')) return null;
          const w = words(el) + ' ' + labelOf(el);
          if (/card|cvv|cvc|coupon|promo|voucher|gift|search|captcha|password|user.?name|login|otp/.test(w)) return null;
          if (tag === 'INPUT' && el.type === 'email') return 'email';
          if (tag === 'INPUT' && el.type === 'tel') return 'phone';
          if (/e.?mail/.test(w)) return 'email';
          if (/phone|mobile|telephone|\\btel\\b/.test(w)) return 'phone';
          if (/first.?name|given.?name|\\bfname|forename/.test(w)) return 'given';
          if (/last.?name|family.?name|surname|\\blname/.test(w)) return 'family';
          if (/company|organi[sz]ation|business/.test(w)) return 'org';
          if (/(address|addr).?(line)?.?2|apartment|\\bapt\\b|suite|\\bunit\\b|\\bflat\\b|floor/.test(w)) return 'line2';
          if (/(address|addr).?(line)?.?3/.test(w)) return 'line3';
          if (/\\bzip|postal|post.?code|pin.?code/.test(w)) return 'postcode';
          if (/city|town|suburb|locality/.test(w)) return 'city';
          if (/state|province|region|county|prefecture/.test(w)) return 'region';
          if (/country/.test(w)) return 'country';
          if (/address|street|addr/.test(w)) return tag === 'TEXTAREA' ? 'street' : 'line1';
          if (/full.?name|your.?name|recipient|\\bname\\b/.test(w)) return 'name';
          return null;
        };
        const addressForm = el => {
          const scope = (el && el.form) || document;
          const parts = new Set([...scope.querySelectorAll('input, select, textarea')].filter(shown).map(addressPart).filter(Boolean));
          return ['street', 'line1', 'city', 'postcode', 'region', 'country'].filter(p => parts.has(p)).length >= 2;
        };
        const cardPart = el => {
          if (!el || (el.tagName !== 'INPUT' && el.tagName !== 'SELECT')) return null;
          const m = /cc-(name|number|exp-month|exp-year|exp|csc)\\b/.exec((el.getAttribute('autocomplete') || '').toLowerCase());
          if (m) return m[1];
          const w = words(el) + ' ' + labelOf(el);
          if (/name.?on|holder|cc.?name/.test(w)) return 'name';
          if (/card.?num|cc.?num|cardnumber/.test(w)) return 'number';
          if (/exp.*month/.test(w)) return 'exp-month';
          if (/exp.*year/.test(w)) return 'exp-year';
          if (/expiry|expiration|mm.?yy|exp.?date/.test(w)) return 'exp';
          if (/cvc|cvv|csc|security.?code|card.?code/.test(w)) return 'csc';
          return null;
        };

        """

    /// Fills by `mode`: "login" (name and password), "new" (a new password and its repeat), "code", "card", "address".
    static let fillScript = """
        const focus = document.activeElement;
        const scope = (focus && focus.form) || document;
        const setters = {INPUT: HTMLInputElement, TEXTAREA: HTMLTextAreaElement, SELECT: HTMLSelectElement};
        const choose = (s, wants) => {
          const opts = [...s.options];
          for (const want of wants.filter(Boolean).map(w => String(w).toLowerCase())) {
            const o = opts.find(o => o.value.toLowerCase() === want || o.text.trim().toLowerCase() === want)
              || (/^\\d+$/.test(want) ? opts.find(o => /^\\d+$/.test(o.value) && +o.value === +want) : null)
              || opts.find(o => o.text.trim().toLowerCase().startsWith(want));
            if (o) return o.value;
          }
          return null;
        };
        const put = (i, v, ...more) => {
          if (!i || !v) return;
          let value = v;
          if (i.tagName === 'SELECT') { value = choose(i, [v, ...more]); if (value === null) return; }
          else if (i.tagName === 'INPUT' && i.maxLength > 0 && value.length > i.maxLength && more.length) value = more.find(m => m && m.length <= i.maxLength) || value;
          i.focus();
          Object.getOwnPropertyDescriptor(setters[i.tagName].prototype, 'value').set.call(i, value);
          i.dispatchEvent(new Event('input', {bubbles: true}));
          i.dispatchEvent(new Event('change', {bubbles: true}));
        };
        const inputs = [...scope.querySelectorAll('input')].filter(shown);
        if (mode === 'code') {
          put(focus && focus.tagName === 'INPUT' ? focus : inputs.find(i => (i.autocomplete || '') === 'one-time-code'), code);
          return true;
        }
        if (mode === 'card') {
          for (const el of [...scope.querySelectorAll('input, select')].filter(shown)) {
            const p = cardPart(el);
            if (p === 'name') put(el, holder);
            else if (p === 'number') put(el, number);
            else if (p === 'exp') put(el, month + '/' + year.slice(-2));
            else if (p === 'exp-month') put(el, month, String(+month));
            else if (p === 'exp-year') put(el, year, year.slice(-2));
            else if (p === 'csc') put(el, csc);
          }
          return true;
        }
        if (mode === 'address') {
          const v = {name, given, family, org, street, line1, line2, line3, city, region, postcode, phone, email};
          const boxes = [...scope.querySelectorAll('input, select, textarea')].filter(shown).map(el => [el, addressPart(el)]).filter(([, p]) => p);
          const countries = boxes.filter(([, p]) => p === 'country');
          for (const [el] of countries) put(el, el.tagName === 'SELECT' ? countryCode || country : country, country);
          // A state list often loads once the country is picked.
          if (countries.length) await new Promise(r => setTimeout(r, 400));
          const hasLine1 = boxes.some(([, p]) => p === 'line1');
          for (const [el, p] of boxes) {
            if (p === 'country') continue;
            let value = v[p];
            if (p === 'street' && el.tagName !== 'TEXTAREA') value = hasLine1 ? line1 : street.split('\\n').join(', ');
            if (p === 'line1' && !hasLine1) value = street.split('\\n').join(', ');
            if (p === 'name' && !value) value = (given + ' ' + family).trim();
            put(el, value);
          }
          return true;
        }
        const pws = inputs.filter(i => i.type === 'password');
        if (mode === 'new') {
          const targets = pws.length >= 3 ? pws.slice(1) : pws;
          for (const p of targets) put(p, password);
          return true;
        }
        const pw = pws[0];
        let user = null;
        const names = inputs.filter(i => ['text', 'email', 'tel', ''].includes(i.type));
        if (pw) { for (const i of names) if (i.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING) user = i; }
        else if (focus && focus.tagName === 'INPUT' && focus.type !== 'password') user = focus;
        if (user && username) put(user, username);
        if (pw) put(pw, password);
        return !!(user || pw);
        """

    /// Watches sign-in, code, card and address boxes, and forms being sent. Runs in Kea's own world: the page cannot
    /// see or call it.
    static let watchScript = "(() => {\n" + partsScript + """
          let last = 0, sent = '', sentWallet = '';
          const kindOf = el => {
            const isInput = el instanceof HTMLInputElement;
            if (!isInput && !(el instanceof HTMLTextAreaElement)) return null;
            const w = words(el), ac = (el.getAttribute('autocomplete') || '').toLowerCase();
            if (isInput && (ac.includes('cc-') || /card.?num|cc.?num|cvc|cvv|card.?code|expiry|expiration/.test(w))) return 'card';
            if (isInput && (ac === 'one-time-code' || /one.?time|otp|totp|2fa|mfa|verification.?code|auth.?code/.test(w))) return 'otp';
            const pws = [...(el.form || document).querySelectorAll('input[type=password]')].filter(shown);
            if (isInput && el.type === 'password') return (ac === 'new-password' || pws.length > 1 || /new|confirm|create|signup|sign.?up|register/.test(w)) ? 'new' : 'password';
            if (!pws.length && addressPart(el) && addressForm(el)) return 'address';
            if (isInput && ['text', 'email', 'tel', ''].includes(el.type) && (/user|email|login|account|phone|identifier|webauthn/.test(w) || pws.length)) return pws.length > 1 ? 'newname' : 'username';
            return null;
          };
          // Whose password a page with only a password box is asking for (the second step of a sign-in in two
          // steps): the name the page carries in a box it doesn't show, or shows as text beside the box.
          const nameLike = v => typeof v === 'string' && v.trim().length > 0 && v.trim().length <= 200 && !/\\s/.test(v.trim());
          const whose = (scope, pw) => {
            for (const root of scope === document ? [document] : [scope, document]) {
              for (const i of root.querySelectorAll('input[autocomplete~=username], input[type=email], input[name], input[id]')) {
                if (i.type === 'password' || !nameLike(i.value)) continue;
                const ac = (i.getAttribute('autocomplete') || '').toLowerCase();
                const named = /^(identifier|user.?name|user.?id|user|e.?mail|login|loginfmt|login.?hint|account|hiddenemail)$/i.test(i.name || '') || /^(identifier|user.?name|e.?mail|hiddenemail|login)$/i.test(i.id || '');
                if (ac.split(/\\s+/).includes('username') || i.type === 'email' || (named && ['hidden', 'text', 'tel', ''].includes(i.type))) return i.value.trim();
              }
              for (const el of root.querySelectorAll('[data-email], [data-identifier], [data-username], [data-login]')) {
                const v = el.getAttribute('data-email') || el.getAttribute('data-identifier') || el.getAttribute('data-username') || el.getAttribute('data-login');
                if (nameLike(v)) return v.trim();
              }
            }
            // The one address written near the password box: "Hi Amy, amy@example.com".
            // The nearest part of the page around the box that names anybody decides: a help address further away
            // (a footer) never counts, and two addresses there are no answer.
            let box = pw && (pw.form || pw.parentElement);
            for (let up = 0; box && up < 6; up++, box = box.parentElement) {
              const found = [...new Set(((box.innerText || '').slice(0, 2000).match(/[^\\s@<>()"',;:]+@[^\\s@<>()"',;:]+\\.[a-z]{2,}/gi) || []).map(a => a.toLowerCase()))];
              if (found.length) return found.length === 1 ? found[0] : '';
            }
            return '';
          };
          document.addEventListener('focusin', e => {
            const el = e.target, kind = kindOf(el);
            if (!kind || (el.value && kind !== 'new')) return;
            const now = Date.now();
            if (now - last < 1200) return;
            last = now;
            const r = el.getBoundingClientRect();
            const message = {type: 'login', kind, x: r.left, y: r.bottom};
            if (kind === 'password') {
              const scope = el.form || document;
              const boxes = [...scope.querySelectorAll('input')].filter(i => ['text', 'email', 'tel'].includes(i.type) && shown(i));
              if (!boxes.length) message.user = whose(scope, el);
            }
            window.webkit.messageHandlers.kea.postMessage(message);
          }, true);
          let sentName = '';
          const grab = form => {
            const scope = form || document;
            const pws = [...scope.querySelectorAll('input[type=password]')].filter(i => shown(i) && i.value);
            if (!pws.length) {
              // The first of two steps: only a name, sent before the page asks for the password.
              const names = [...scope.querySelectorAll('input')].filter(i => shown(i) && i.value && kindOf(i) === 'username');
              const name = names.length === 1 && !scope.querySelector('input[type=password]') ? names[0].value.trim() : '';
              if (nameLike(name) && name !== sentName) { sentName = name; window.webkit.messageHandlers.kea.postMessage({type: 'username', username: name}); }
              return;
            }
            const password = pws.length >= 3 ? pws[1].value : pws[pws.length - 1].value;
            let user = '';
            for (const i of scope.querySelectorAll('input')) {
              if (i === pws[0]) break;
              if (['text', 'email', 'tel'].includes(i.type) && i.value && shown(i)) user = i.value;
            }
            if (!user) user = whose(scope, pws[0]);
            const key = user + '\\n' + password;
            if (key === sent) return;
            sent = key;
            window.webkit.messageHandlers.kea.postMessage({type: 'credentials', username: user, password});
          };
          const luhn = d => { let s = 0; for (let i = 0; i < d.length; i++) { let n = +d[d.length - 1 - i]; if (i % 2) { n *= 2; if (n > 9) n -= 9; } s += n; } return s % 10 === 0; };
          const valueOf = el => el.tagName === 'SELECT' ? (el.value && el.selectedOptions[0] ? el.selectedOptions[0].text.trim() : '') : (el.value || '').trim();
          // A card or an address being sent, for Kea to offer to keep. Never the card's security code.
          const grabWallet = form => {
            const scope = form || document;
            const boxes = [...scope.querySelectorAll('input, select, textarea')].filter(shown);
            if (boxes.some(i => i.type === 'password')) return;
            const card = {};
            for (const el of boxes) {
              const p = cardPart(el), v = valueOf(el);
              if (!p || !v || p === 'csc') continue;
              const key = {name: 'name', number: 'number', exp: 'exp', 'exp-month': 'month', 'exp-year': 'year'}[p];
              if (key && !card[key]) card[key] = el.tagName === 'SELECT' ? el.value : v;
            }
            const digits = (card.number || '').replace(/\\D/g, '');
            const message = {type: 'wallet'};
            if (digits.length >= 13 && digits.length <= 19 && luhn(digits)) message.card = card;
            const address = {};
            for (const el of boxes) {
              const p = addressPart(el), v = valueOf(el);
              if (p && v && !address[p]) address[p] = v;
            }
            if ((address.line1 || address.street) && (address.city || address.postcode)) message.address = address;
            if (!message.card && !message.address) return;
            const key = JSON.stringify(message);
            if (key === sentWallet) return;
            sentWallet = key;
            window.webkit.messageHandlers.kea.postMessage(message);
          };
          const sending = form => { grab(form); grabWallet(form); };
          document.addEventListener('submit', e => sending(e.target), true);
          document.addEventListener('click', e => {
            const b = e.target.closest && e.target.closest('button, input[type=submit], [role=button]');
            if (!b) return;
            const label = (b.innerText || b.value || b.getAttribute('aria-label') || '').toLowerCase();
            if (b.type !== 'submit' && !/sign|log|continue|next|submit|register|join|create|save|update|done|enter|pay|order|checkout|place|confirm|ship|deliver/.test(label)) return;
            const form = b.form || b.closest('form');
            setTimeout(() => sending(form), 0);
          }, true);
          document.addEventListener('keydown', e => {
            if (e.key === 'Enter' && e.target instanceof HTMLInputElement) sending(e.target.form);
          }, true);
        })();
        """
}

/// A sign-in, card or address waiting for the user to say Save, Not Now or Never.
@MainActor @Observable
final class SaveOffer {
    static let shared = SaveOffer()

    struct Pending: Equatable {
        let tabID: String
        let site: String
        let url: String
        let username: String
        let password: String
        let update: Bool
        /// A card or an address to keep, instead of a sign-in.
        var wallet: VaultItem? = nil
    }

    var pending: Pending?
    /// Offers waiting for this one to be answered: the address sent with a card.
    @ObservationIgnored var queue: [Pending] = []
    /// "Never" while the vault was locked: kept until Kea quits, and put in the vault when it opens.
    @ObservationIgnored var never: Set<String> = []
    @ObservationIgnored private var timer: Task<Void, Never>?

    func expire() {
        timer?.cancel()
        let current = pending
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard let self, !Task.isCancelled, self.pending == current else { return }
            self.next()
        }
    }

    /// The next waiting offer, or none.
    private func next() {
        withAnimation(.snappy) { pending = queue.isEmpty ? nil : queue.removeFirst() }
        if pending != nil { expire() }
    }

    func save() {
        guard let pending else { return }
        next()
        if let item = pending.wallet {
            let what = item.kind == .card ? "card" : "address"
            Task {
                guard await VaultPrompt.ready(reason: "Unlock to save this \(what).") else { return }
                if Vault.shared.hasLike(item) { AppModel.shared.toast("That \(what) is already saved"); return }
                Vault.shared.save(item)
                AppModel.shared.toast("Saved the \(what). It’s in Settings › Passwords")
            }
            return
        }
        Task {
            guard await VaultPrompt.ready(reason: "Unlock to save the password for \(pending.site).") else { return }
            let vault = Vault.shared
            for site in never { vault.neverSave(site) }
            if var known = Autofill.known(for: pending.site, username: pending.username, in: vault) {
                guard known.password != pending.password else { AppModel.shared.toast("That password is already saved for \(pending.site)"); return }
                known.setPassword(pending.password)
                vault.save(known)
                AppModel.shared.toast("Updated the password for \(known.username.isEmpty ? pending.site : known.username)")
            } else {
                vault.save(.login(name: pending.site, site: pending.site, username: pending.username, password: pending.password))
                AppModel.shared.toast("Saved the password for \(pending.site)")
            }
        }
    }

    func neverForSite() {
        guard let pending else { return }
        never.insert(pending.site)
        if Vault.shared.state == .unlocked { Vault.shared.neverSave(pending.site) }
        next()
    }

    func dismiss() { next() }
}

/// "Save password for github.com?" (or "Save this card?") under the toolbar, after you send a form.
struct SaveLoginBar: View {
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    private let offer = SaveOffer.shared

    var body: some View {
        if let pending = offer.pending, pending.tabID == browser.tab?.id {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: symbol(pending)).font(.system(size: 16, weight: .semibold)).foregroundStyle(chrome.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(pending)).font(theme.font(weight: .semibold)).foregroundStyle(theme.ink)
                        Text(detail(pending)).font(theme.font(-1)).foregroundStyle(theme.ink2).lineLimit(1)
                    }
                }
                HStack(spacing: 8) {
                    if pending.wallet == nil {
                        Button("Never for This Site") { offer.neverForSite() }.buttonStyle(BarButtonStyle())
                    }
                    Spacer(minLength: 8)
                    Button("Not Now") { offer.dismiss() }.buttonStyle(BarButtonStyle()).keyboardShortcut(.cancelAction)
                    Button(pending.update ? "Update" : "Save") { offer.save() }.buttonStyle(BarButtonStyle(main: true))
                }
            }
            .padding(16)
            .frame(width: 360)
            .glassBehind(.regular.tint(theme.panel.opacity(0.6)), in: shape)
            .overlay(shape.strokeBorder(chrome.ink.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.25), radius: 20, y: 8)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func symbol(_ p: SaveOffer.Pending) -> String {
        switch p.wallet?.kind { case .card?: "creditcard.fill"; case .address?: "house.fill"; default: "key.fill" }
    }

    private func title(_ p: SaveOffer.Pending) -> String {
        let desk = browser.desk.name
        switch p.wallet?.kind {
        case .card?: return "Save this card for \(desk)?"
        case .address?: return "Save this address for \(desk)?"
        default: return p.update ? "Update the password for \(p.site)?" : "Save the password for \(p.site)?"
        }
    }

    private func detail(_ p: SaveOffer.Pending) -> String {
        if let item = p.wallet {
            if item.kind == .card { return "\(item.name) •••• \(item.number.suffix(4))" + (item.cardholder.isEmpty ? "" : " · \(item.cardholder)") }
            return [item.fullName, item.addressSummary].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return p.username.isEmpty ? "No user name" : p.username
    }
}

/// A site's icon from Kea's icon cache, by name.
struct SiteIcon: View {
    let site: String
    var size: CGFloat = 16
    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon { Image(nsImage: icon).resizable().interpolation(.high) }
            else { Image(systemName: "globe").resizable().scaledToFit().foregroundStyle(.secondary) }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size / 4, style: .continuous))
        .task(id: site) {
            if let url = URL(string: "https://\(site)/") { icon = await Favicons.icon(for: url) }
        }
    }
}
