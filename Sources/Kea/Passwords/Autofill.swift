import AppKit
import KeaCore
import SwiftUI
import WebKit

/// Filling in sign-ins, codes and cards from the vault, making strong passwords, and offering to save a sign-in.
@MainActor
enum Autofill {
    /// Pages where "Unlock Passwords…" was offered already, so it shows once a page.
    private static var askedToUnlock: [String: String] = [:]

    static func isLocal(_ host: String) -> Bool { host == "localhost" || host == "127.0.0.1" || host.hasSuffix(".localhost") }

    /// A sign-in, code or card box got focus. Kea offers what fits, in a menu under it.
    static func offer(in tab: WebTab, at point: CGPoint, kind: String) {
        guard let url = tab.webView.url, let host = url.host?.lowercased(), url.scheme == "https" || isLocal(host) else { return }
        let vault = Vault.shared
        vault.start()
        var entries: [(title: String, symbol: String, run: () -> Void)] = []
        let site = Vault.site(of: host) ?? host

        if kind == "new" || kind == "newname" {
            let made = PasswordGenerator.make()
            entries.append(("Use Strong Password  \(made)", "wand.and.stars", { [weak tab] in
                guard let tab else { return }
                Task { await fill(tab, mode: "new", ["password": made], site: host) }
            }))
        }
        switch vault.state {
        case .none:
            // Sign-ins saved before the vault existed: they fill again once the vault is made.
            guard ["username", "password"].contains(kind), vault.hasLegacy, askedToUnlock[tab.id] != url.absoluteString else { break }
            askedToUnlock[tab.id] = url.absoluteString
            entries.append(("Set Up Passwords to Fill This…", "lock.shield.fill", { [weak tab] in
                Task {
                    guard await VaultPrompt.ready(reason: "Your saved passwords move into a vault locked with a master password."), let tab else { return }
                    offer(in: tab, at: point, kind: kind)
                }
            }))
        case .locked:
            guard ["username", "password", "otp", "card"].contains(kind), askedToUnlock[tab.id] != url.absoluteString else { break }
            askedToUnlock[tab.id] = url.absoluteString
            entries.append(("Unlock Passwords…", "lock.fill", { [weak tab] in
                Task {
                    guard await VaultPrompt.ready(reason: "Unlock to fill in your sign-in for \(site)."), let tab else { return }
                    offer(in: tab, at: point, kind: kind)
                }
            }))
        case .unlocked:
            let logins = vault.logins(for: host)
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
                for card in vault.cards {
                    entries.append(("\(card.name)  •••• \(card.number.suffix(4))", "creditcard.fill", { [weak tab] in
                        guard let tab else { return }
                        Task {
                            await fill(tab, mode: "card", ["holder": card.cardholder, "number": card.number.filter(\.isNumber),
                                                           "month": card.expiryMonth, "year": card.expiryYear, "csc": card.code], site: host)
                        }
                    }))
                }
            default:
                for item in logins {
                    let title = item.username.isEmpty ? "Password for \(item.name)" : item.username
                    entries.append((item.sites.contains(site) ? title : "\(title)  (\(item.sites.first ?? ""))", "key.fill", { [weak tab] in
                        guard let tab else { return }
                        Task {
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

    /// Fills the form that has focus, the way typing would. Checks the page is still on the same site first.
    /// `site` is the host the values were chosen for: if the page has moved to another owner since, nothing is filled.
    static func fill(_ tab: WebTab, mode: String, _ values: [String: String], site: String) async {
        guard let url = tab.webView.url, let host = url.host?.lowercased(), url.scheme == "https" || isLocal(host) else { return }
        guard Vault.base(of: host) == Vault.base(of: site) else {
            AppModel.shared.toast("The page moved to \(host), so Kea didn’t fill in what was meant for \(site)")
            return
        }
        var arguments: [String: Any] = ["mode": mode]
        for key in ["username", "password", "code", "holder", "number", "month", "year", "csc"] { arguments[key] = values[key] ?? "" }
        _ = await tab.webView.run(fillScript, arguments)
        Vault.shared.used()
    }

    // MARK: Saving a sign-in

    /// The page sent a name and password as you signed in. Kea offers to save them, unless it has them already.
    static func captured(in tab: WebTab, username: String, password: String) {
        guard !password.isEmpty, let url = tab.webView.url, let host = url.host?.lowercased(),
              url.scheme == "https" || isLocal(host), !tab.desk.isGhost || Vault.shared.state == .unlocked else { return }
        let site = Vault.site(of: host) ?? host
        let vault = Vault.shared
        var update = false
        if vault.state == .unlocked {
            if vault.contents.neverSave.contains(site) { return }
            if let known = vault.logins(for: host).first(where: { $0.username == username }) {
                if known.password == password { return }
                update = true
            }
        }
        if SaveOffer.shared.never.contains(site) { return }
        withAnimation(.snappy) {
            SaveOffer.shared.pending = .init(tabID: tab.id, site: site, url: url.absoluteString, username: username, password: password, update: update)
        }
        SaveOffer.shared.expire()
    }

    // MARK: Page scripts

    /// Fills by `mode`: "login" (name and password), "new" (a new password and its repeat), "code", "card".
    static let fillScript = """
        const shown = i => i.offsetWidth > 0 || i.offsetHeight > 0;
        const focus = document.activeElement;
        const scope = (focus && focus.form) || document;
        const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
        const put = (i, v) => { if (!i || !v) return; i.focus(); setter.call(i, v); i.dispatchEvent(new Event('input', {bubbles: true})); i.dispatchEvent(new Event('change', {bubbles: true})); };
        const inputs = [...scope.querySelectorAll('input')].filter(shown);
        const words = i => ((i.name || '') + ' ' + (i.id || '') + ' ' + (i.placeholder || '') + ' ' + (i.getAttribute('aria-label') || '')).toLowerCase();
        if (mode === 'code') {
          put(focus && focus.tagName === 'INPUT' ? focus : inputs.find(i => (i.autocomplete || '') === 'one-time-code'), code);
          return true;
        }
        if (mode === 'card') {
          const find = (acs, re) => inputs.find(i => acs.includes((i.autocomplete || '').toLowerCase())) || inputs.find(i => re.test(words(i)));
          put(find(['cc-name'], /name.?on|holder|cc.?name/), holder);
          put(find(['cc-number'], /card.?num|cc.?num|cardnumber/), number);
          const both = find(['cc-exp'], /expiry|expiration|mm.?yy|exp.?date/);
          if (both) put(both, month + '/' + year.slice(-2));
          else { put(find(['cc-exp-month'], /exp.*month/), month); put(find(['cc-exp-year'], /exp.*year/), year); }
          put(find(['cc-csc'], /cvc|cvv|csc|security.?code|card.?code/), csc);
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

    /// Watches sign-in, code and card boxes, and sign-ins being sent. Runs in Kea's own world: the page cannot see or call it.
    static let watchScript = """
        (() => {
          let last = 0, sent = '';
          const shown = i => i.offsetWidth > 0 || i.offsetHeight > 0;
          const words = i => ((i.name || '') + ' ' + (i.id || '') + ' ' + (i.autocomplete || '') + ' ' + (i.placeholder || '') + ' ' + (i.getAttribute('aria-label') || '')).toLowerCase();
          const kindOf = el => {
            if (!(el instanceof HTMLInputElement)) return null;
            const w = words(el), ac = (el.autocomplete || '').toLowerCase();
            if (ac.startsWith('cc-') || /card.?num|cc.?num|cvc|cvv|card.?code|expiry|expiration/.test(w)) return 'card';
            if (ac === 'one-time-code' || /one.?time|otp|totp|2fa|mfa|verification.?code|auth.?code/.test(w)) return 'otp';
            const pws = [...(el.form || document).querySelectorAll('input[type=password]')].filter(shown);
            if (el.type === 'password') return (ac === 'new-password' || pws.length > 1 || /new|confirm|create|signup|sign.?up|register/.test(w)) ? 'new' : 'password';
            if (['text', 'email', 'tel', ''].includes(el.type) && (/user|email|login|account|phone|identifier/.test(w) || pws.length)) return pws.length > 1 ? 'newname' : 'username';
            return null;
          };
          document.addEventListener('focusin', e => {
            const el = e.target, kind = kindOf(el);
            if (!kind || (el.value && kind !== 'new')) return;
            const now = Date.now();
            if (now - last < 1200) return;
            last = now;
            const r = el.getBoundingClientRect();
            window.webkit.messageHandlers.kea.postMessage({type: 'login', kind, x: r.left, y: r.bottom});
          }, true);
          const grab = form => {
            const scope = form || document;
            const pws = [...scope.querySelectorAll('input[type=password]')].filter(i => shown(i) && i.value);
            if (!pws.length) return;
            const password = pws.length >= 3 ? pws[1].value : pws[pws.length - 1].value;
            let user = '';
            for (const i of scope.querySelectorAll('input')) {
              if (i === pws[0]) break;
              if (['text', 'email', 'tel'].includes(i.type) && i.value && shown(i)) user = i.value;
            }
            if (!user) { const named = scope.querySelector('input[autocomplete~=username]'); if (named) user = named.value; }
            const key = user + '\\n' + password;
            if (key === sent) return;
            sent = key;
            window.webkit.messageHandlers.kea.postMessage({type: 'credentials', username: user, password});
          };
          document.addEventListener('submit', e => grab(e.target), true);
          document.addEventListener('click', e => {
            const b = e.target.closest && e.target.closest('button, input[type=submit], [role=button]');
            if (!b) return;
            const label = (b.innerText || b.value || b.getAttribute('aria-label') || '').toLowerCase();
            if (b.type !== 'submit' && !/sign|log|continue|next|submit|register|join|create|save|update|done|enter/.test(label)) return;
            const form = b.form || b.closest('form');
            setTimeout(() => grab(form), 0);
          }, true);
          document.addEventListener('keydown', e => {
            if (e.key === 'Enter' && e.target instanceof HTMLInputElement) grab(e.target.form);
          }, true);
        })();
        """
}

/// A sign-in waiting for the user to say Save, Not Now or Never.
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
    }

    var pending: Pending?
    /// "Never" while the vault was locked: kept until Kea quits, and put in the vault when it opens.
    @ObservationIgnored var never: Set<String> = []
    @ObservationIgnored private var timer: Task<Void, Never>?

    func expire() {
        timer?.cancel()
        let current = pending
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard let self, !Task.isCancelled, self.pending == current else { return }
            withAnimation(.snappy) { self.pending = nil }
        }
    }

    func save() {
        guard let pending else { return }
        withAnimation(.snappy) { self.pending = nil }
        Task {
            guard await VaultPrompt.ready(reason: "Unlock to save the password for \(pending.site).") else { return }
            let vault = Vault.shared
            for site in never { vault.neverSave(site) }
            if var known = vault.logins(for: pending.site).first(where: { $0.username == pending.username }) {
                known.setPassword(pending.password)
                vault.save(known)
                AppModel.shared.toast("Updated the password for \(pending.site)")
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
        withAnimation(.snappy) { self.pending = nil }
    }

    func dismiss() { withAnimation(.snappy) { pending = nil } }
}

/// "Save password for github.com?" under the toolbar, after you sign in.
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
                    Image(systemName: "key.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(chrome.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pending.update ? "Update the password for \(pending.site)?" : "Save the password for \(pending.site)?")
                            .font(theme.font(weight: .semibold)).foregroundStyle(theme.ink)
                        Text(pending.username.isEmpty ? "No user name" : pending.username)
                            .font(theme.font(-1)).foregroundStyle(theme.ink2).lineLimit(1)
                    }
                }
                HStack(spacing: 8) {
                    Button("Never for This Site") { offer.neverForSite() }.buttonStyle(BarButtonStyle())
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
