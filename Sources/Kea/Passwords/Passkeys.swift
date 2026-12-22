import AppKit
import CryptoKit
import KeaCore
import LocalAuthentication
import Security
import WebKit

/// Passkeys kept in Kea's vault. A page asks through `navigator.credentials`; Kea checks the page's real origin
/// (WebKit's, never what the page says), asks the user with Touch ID or the Mac's password, and answers with a key
/// from the vault. The private keys never leave the vault.
@MainActor
final class Passkeys {
    static let shared = Passkeys()

    /// A sign-in a page asked for.
    struct Request {
        let id: Int
        let tabID: String
        /// The desk the tab is in. A passkey kept for one desk is offered only there.
        let desk: Desk
        let host: String
        let rpID: String
        let origin: String
        let challenge: Data
        /// Credential ids the site will take, base64url. Empty: any of the site's passkeys.
        let allowed: [String]
        let reply: (Any?, String?) -> Void
    }

    /// Sign-ins a page asked for quietly ("conditional"): they wait until the user picks a passkey under a sign-in box.
    private var waiting: [String: Request] = [:]
    /// Tabs with a passkey question open.
    private var busy: Set<String> = []
    /// Tabs whose page has had its one question without a click. Cleared when the page changes.
    private var askedUnclicked: Set<String> = []
    /// What Kea asked last, for test runs.
    var lastAsked = ""

    /// A page asks only after the user clicked or typed in it, as Safari wants.
    private static let inputWindow: TimeInterval = 20

    /// The answer that hands a request back to the Mac's own passkeys (Apple Passwords, a phone, a security key),
    /// as before Kea had any: for sites Kea keeps no passkey for, and requests Kea can't serve.
    static let toTheMac: [String: Any] = ["pass": true]
    /// How many requests went to the Mac, for test runs.
    var passedOn = 0

    private func passOn(_ reply: (Any?, String?) -> Void) {
        passedOn += 1
        reply(Self.toTheMac, nil)
    }

    // MARK: A trail for finding faults

    /// Where passkey requests are noted when Kea is started with KEA_PASSKEY_LOG=1: sites, counts and outcomes, never
    /// keys, ids or challenges. Off otherwise, so nothing about where passkeys are used is kept.
    private static let trail: URL? = ProcessInfo.processInfo.environment["KEA_PASSKEY_LOG"] == "1"
        ? AppModel.shared.supportDir.appendingPathComponent("passkey-log.txt") : nil
    private static let trailTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    func note(_ text: @autoclosure () -> String) {
        guard let url = Self.trail else { return }
        let line = Data((Self.trailTime.string(from: Date()) + "  " + text() + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: url, options: .atomic)
        }
    }

    /// The parts of a request worth noting: which settings the site asked for, by name only.
    private static func outline(_ options: [String: Any], _ names: [String]) -> String {
        names.compactMap { name in
            guard let value = options[name] else { return nil }
            if let list = value as? [Any] { return "\(name) ×\(list.count)" }
            if let map = value as? [String: Any] { return "\(name) {\(map.keys.sorted().joined(separator: ","))}" }
            return "\(name) \(value)"
        }.joined(separator: ", ")
    }

    // MARK: Messages from pages

    func handle(_ message: WKScriptMessage, tab: WebTab, reply: @escaping (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any], let op = body["op"] as? String else {
            reply(nil, "NotAllowedError: The request could not be read."); return
        }
        let id = (body["id"] as? NSNumber)?.intValue ?? 0
        if op == "abort" {
            if let request = waiting[tab.id], request.id == id {
                waiting[tab.id] = nil
                request.reply(nil, "AbortError: The request was stopped.")
            }
            if let phone = phones[tab.id], phone.requestID == id { phone.cancel() }
            reply(true, nil)
            return
        }
        let frame = message.frameInfo
        let origin = frame.securityOrigin
        let scheme = origin.protocol.lowercased(), host = origin.host.lowercased()
        switch op {
        case "caps":
            // "What can this browser do with passkeys?" Kea makes and keeps them on any site's own page; the Mac's
            // (Apple Passwords, a phone) are in reach only with Apple's permission.
            let kea = frame.isMainFrame && (scheme == "https" || (scheme == "http" && Autofill.isLocal(host)))
            reply(["kea": kea, "mac": Self.usesApplePasskeys], nil); return
        case "macFailed":
            note("the Mac refused on \(host): \(body["name"] as? String ?? "?"): \((body["message"] as? String ?? "").prefix(160))\(body["quiet"] as? Bool == true ? " (quiet)" : "")")
            if body["quiet"] as? Bool != true { macFailed(host: host) }
            reply(true, nil); return
        default: break
        }
        guard frame.isMainFrame, scheme == "https" || (scheme == "http" && Autofill.isLocal(host)) else {
            passOn(reply); return
        }
        let options = body["options"] as? [String: Any] ?? [:]
        let page = Passkey.origin(scheme: scheme, host: host, port: origin.port)
        let asked = reply
        let reply: (Any?, String?) -> Void = { [weak self] value, problem in
            let answer = value as? [String: Any]
            let by = answer?["pass"] as? Bool == true ? "handed to the Mac"
                : answer?["attachment"] as? String == "cross-platform" ? "answered by a phone" : "answered by Kea"
            self?.note("\(op) #\(id) on \(host) → \(problem ?? by)")
            asked(value, problem)
        }
        switch op {
        case "create": create(options, id: id, host: host, origin: page, tab: tab, reply: reply)
        case "get": get(options, id: id, conditional: body["mediation"] as? String == "conditional", host: host, origin: page, tab: tab, reply: reply)
        default: reply(nil, "NotSupportedError: Kea does not know that request.")
        }
    }

    /// The page moved on: a quiet sign-in it asked for is over.
    func pageChanged(_ tab: WebTab) {
        askedUnclicked.remove(tab.id)
        phones.removeValue(forKey: tab.id)?.cancel()
        guard let request = waiting.removeValue(forKey: tab.id) else { return }
        request.reply(nil, "AbortError: The page moved on.")
    }

    /// Whether Apple lets Kea use the Mac's own passkeys (Apple Passwords) on any site. Without it, WebKit can't.
    static let usesApplePasskeys: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return (SecTaskCopyValueForEntitlement(task, "com.apple.developer.web-browser.public-key-credential" as CFString, nil) as? Bool) == true
    }()

    private var macFailedShown: [String: Date] = [:]

    /// A sign-in handed to the Mac failed. Without Apple's permission it always does, and the page only says that
    /// something went wrong: say why each time (a page that asks again at once gets one note, not a pile).
    private func macFailed(host: String) {
        guard !Self.usesApplePasskeys, Date().timeIntervalSince(macFailedShown[host] ?? .distantPast) > 15 else { return }
        macFailedShown[host] = Date()
        lastAsked = "mac failed on \(host)"
        AppModel.shared.toast("Kea can't use passkeys saved in Apple Passwords here. Choose another way to sign in on this page.")
    }

    // MARK: Making a passkey

    private func create(_ options: [String: Any], id: Int, host: String, origin: String, tab: WebTab, reply: @escaping (Any?, String?) -> Void) {
        let rp = options["rp"] as? [String: Any] ?? [:]
        let rpID = ((rp["id"] as? String) ?? host).lowercased()
        // What Kea can't make (another site's id, other key types, odd requests) goes to the Mac, which says yes or no.
        let algorithms = (options["pubKeyCredParams"] as? [[String: Any]] ?? []).compactMap { ($0["alg"] as? NSNumber)?.intValue }
        note("create on \(host): rp \(rpID), key types \(algorithms), \(Self.outline(options, ["attestation", "excludeCredentials", "extensions", "hints", "timeout"])), "
             + "wants \(Self.outline(options["authenticatorSelection"] as? [String: Any] ?? [:], ["authenticatorAttachment", "residentKey", "requireResidentKey", "userVerification"]))")
        guard Passkey.allowed(rpID: rpID, host: host), Passkey.supportsES256(algorithms),
              let challenge = (options["challenge"] as? String).flatMap(Passkey.data(base64url:)),
              let user = options["user"] as? [String: Any],
              let userID = (user["id"] as? String).flatMap(Passkey.data(base64url:)), (1...64).contains(userID.count) else {
            passOn(reply); return
        }
        let name = (user["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let display = (user["displayName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let exclude = Set((options["excludeCredentials"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
        let wantsProps = ((options["extensions"] as? [String: Any])?["credProps"] as? Bool) == true
        guard ready(tab, reply: reply) else { return }
        // A site that asks for a passkey kept on another device (Google's "Use another device") gets a phone, not Kea's
        // own vault. The sheet still offers Kea.
        let selection = options["authenticatorSelection"] as? [String: Any] ?? [:]
        let wantsPhone = Self.phoneFirst && (selection["authenticatorAttachment"] as? String == "cross-platform"
                                             || (options["hints"] as? [String])?.first == "hybrid")

        busy.insert(tab.id)
        Task {
            defer { busy.remove(tab.id) }
            let account = name.isEmpty ? display : name
            if wantsPhone {
                let keeps = ["required", "preferred"].contains(selection["residentKey"] as? String ?? "") || selection["requireResidentKey"] as? Bool == true
                let made = PhoneSignIn.Ask.What.create(
                    siteName: (rp["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    account: .init(id: userID, name: name, displayName: display),
                    algorithms: algorithms.isEmpty ? [-7, -257] : algorithms,
                    exclude: exclude.compactMap(Passkey.data(base64url:)), keepOnPhone: keeps,
                    keepProof: ["direct", "indirect", "enterprise"].contains(options["attestation"] as? String ?? ""))
                let client = Passkey.clientData(type: "webauthn.create", challenge: challenge, origin: origin)
                let ask = PhoneSignIn.Ask(what: made, rpID: rpID, clientDataHash: Data(SHA256.hash(data: client)),
                                          wantsOwnerCheck: selection["userVerification"] as? String != "discouraged", offerKea: true)
                note("create #\(id) on \(host): the site wants another device: asking for a phone")
                switch await phone(ask, id: id, what: "phone passkey for \(rpID)", tab: tab) {
                case .created(let key):
                    guard stillOn(host, tab) else { reply(nil, "NotAllowedError: The page moved on."); return }
                    var out: [String: Any] = ["id": Passkey.base64url(key.credentialID),
                                              "clientDataJSON": Passkey.base64url(client),
                                              "attestationObject": Passkey.base64url(key.attestationObject),
                                              "authenticatorData": Passkey.base64url(key.authenticatorData),
                                              "algorithm": key.algorithm, "credProps": wantsProps,
                                              "transports": ["hybrid", "internal"], "attachment": "cross-platform"]
                    if let spki = key.publicKey { out["publicKey"] = Passkey.base64url(spki) }
                    reply(out, nil)
                    AppModel.shared.toast("Saved a passkey for \(rpID) on your phone")
                    return
                case .keepInKea:
                    break
                case .failed(let text, let pageError):
                    AppModel.shared.toast(text)
                    reply(nil, pageError); return
                case .cancelled, .signedIn:
                    reply(nil, "NotAllowedError: The passkey was not saved."); return
                }
            }
            guard await confirm(reason: account.isEmpty ? "save a passkey for \(rpID)" : "save a passkey for \(account) on \(rpID)",
                                unlockReason: "Unlock to save a passkey for \(rpID).") else {
                reply(nil, "NotAllowedError: The passkey was not saved."); return
            }
            guard stillOn(host, tab) else { reply(nil, "NotAllowedError: The page moved on."); return }
            let vault = Vault.shared
            if vault.passkeys(rpID: rpID, in: tab.desk).contains(where: { exclude.contains($0.credentialID) }) {
                AppModel.shared.toast("You already have a passkey for this account on \(rpID)")
                reply(nil, "InvalidStateError: This account already has a passkey in Kea."); return
            }
            let key = P256.Signing.PrivateKey()
            let credentialID = VaultCrypto.randomBytes(16)
            let auth = Passkey.authenticatorData(rpID: rpID, verified: true, credentialID: credentialID, publicKey: key.publicKey)
            let client = Passkey.clientData(type: "webauthn.create", challenge: challenge, origin: origin)

            var item = VaultItem(kind: .passkey, name: rpID)
            item.sites = [rpID]
            item.username = account
            item.displayName = display
            item.credentialID = Passkey.base64url(credentialID)
            item.userHandle = Passkey.base64url(userID)
            item.privateKey = key.rawRepresentation.base64EncodedString()
            // A new passkey for the same account takes the old one's place, as the site now knows only the new one.
            if let old = vault.passkeys(rpID: rpID, in: tab.desk).first(where: { $0.userHandle == item.userHandle }) {
                item.id = old.id
                item.favourite = old.favourite
                item.desk = old.desk
            }
            vault.save(item)
            reply(["id": item.credentialID,
                   "clientDataJSON": Passkey.base64url(client),
                   "attestationObject": Passkey.base64url(Passkey.attestationObject(authenticatorData: auth)),
                   "authenticatorData": Passkey.base64url(auth),
                   "publicKey": Passkey.base64url(key.publicKey.derRepresentation),
                   "credProps": wantsProps], nil)
            AppModel.shared.toast("Saved a passkey for \(rpID)")
        }
    }

    // MARK: Signing in

    private func get(_ options: [String: Any], id: Int, conditional: Bool, host: String, origin: String, tab: WebTab,
                     reply: @escaping (Any?, String?) -> Void) {
        let rpID = ((options["rpId"] as? String) ?? host).lowercased()
        guard Passkey.allowed(rpID: rpID, host: host),
              let challenge = (options["challenge"] as? String).flatMap(Passkey.data(base64url:)) else {
            passOn(reply); return
        }
        let allowed = (options["allowCredentials"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        let request = Request(id: id, tabID: tab.id, desk: tab.desk, host: host, rpID: rpID, origin: origin, challenge: challenge, allowed: allowed, reply: reply)

        if conditional {
            note("get #\(id) on \(host): quiet, rp \(rpID), site lists \(allowed.count) passkeys: waits for a pick under the sign-in box")
            // It waits for a pick from the menu under the sign-in box. A newer request takes its place.
            waiting.removeValue(forKey: tab.id)?.reply(nil, "AbortError: A newer request took its place.")
            waiting[tab.id] = request
            return
        }
        let vault = Vault.shared
        vault.start()
        note("get #\(id) on \(host): rp \(rpID), site lists \(allowed.count) passkeys, \(Self.outline(options, ["userVerification", "extensions", "hints", "timeout"])); "
             + "vault \(vault.state), Kea may have one of them: \(vault.mayHavePasskey(rpID: rpID, among: allowed, in: tab.desk))"
             + (vault.state == .unlocked ? ", Kea has \(vault.passkeys(rpID: rpID, in: tab.desk).count) for this site, \(candidates(for: request).count) on the site's list" : "")
             + ", last click \(Int(Date().timeIntervalSince(tab.lastUserInput).rounded())) s ago")
        let mine = vault.mayHavePasskey(rpID: rpID, among: allowed, in: tab.desk)
        // No Kea passkey for this site (or none the site asks for). With Apple's permission the Mac's own passkeys
        // answer; without it, a phone can.
        guard mine || Self.phoneFirst else { passOn(reply); return }
        guard ready(tab, reply: reply) else { return }
        busy.insert(tab.id)
        Task {
            defer { busy.remove(tab.id) }
            guard mine else { await elsewhere(request, options: options, tab: tab); return }
            let wasOpen = vault.state == .unlocked
            if !wasOpen {
                // Not unlocked: the passkey may be kept elsewhere instead.
                guard await VaultPrompt.ready(reason: "Unlock to sign in to \(rpID) with a passkey saved in Kea.") else {
                    await elsewhere(request, options: options, tab: tab); return
                }
            }
            let choices = candidates(for: request)
            guard !choices.isEmpty else { await elsewhere(request, options: options, tab: tab); return }
            let picked: VaultItem
            switch await choose(choices, rpID: rpID, tab: tab) {
            case .item(let item): picked = item
            case .elsewhere: await elsewhere(request, options: options, tab: tab); return
            case .none: reply(nil, "NotAllowedError: No passkey was picked."); return
            }
            if wasOpen {
                guard await Self.verify("sign in to \(rpID) as \(label(picked))") else {
                    reply(nil, "NotAllowedError: The sign-in was not allowed."); return
                }
            }
            guard stillOn(host, tab) else { reply(nil, "NotAllowedError: The page moved on."); return }
            answer(request, with: picked)
        }
    }

    /// Passkeys for a quiet sign-in the page on this tab is waiting on, for the menu under its sign-in box.
    func choices(for tab: WebTab) -> [VaultItem] {
        guard let request = waiting[tab.id], Vault.shared.state == .unlocked, stillOn(request.host, tab) else { return [] }
        return candidates(for: request)
    }

    /// The user picked a passkey from the menu under the sign-in box.
    func pick(_ item: VaultItem, for tab: WebTab) {
        // Only a passkey this request and this desk may use: never one picked from somewhere else.
        guard let request = waiting[tab.id], stillOn(request.host, tab),
              candidates(for: request).contains(where: { $0.id == item.id }) else { return }
        Task {
            guard await Self.verify("sign in to \(request.rpID) as \(label(item))") else { return }
            guard waiting[tab.id]?.id == request.id, stillOn(request.host, tab) else { return }
            waiting[tab.id] = nil
            answer(request, with: item)
        }
    }

    private func answer(_ request: Request, with item: VaultItem) {
        guard let raw = Data(base64Encoded: item.privateKey), let key = try? P256.Signing.PrivateKey(rawRepresentation: raw) else {
            request.reply(nil, "UnknownError: That passkey could not be read."); return
        }
        let auth = Passkey.authenticatorData(rpID: request.rpID, verified: true)
        let client = Passkey.clientData(type: "webauthn.get", challenge: request.challenge, origin: request.origin)
        guard let signature = try? Passkey.sign(authenticatorData: auth, clientData: client, with: key) else {
            request.reply(nil, "UnknownError: The sign-in could not be signed."); return
        }
        request.reply(["id": item.credentialID,
                       "clientDataJSON": Passkey.base64url(client),
                       "authenticatorData": Passkey.base64url(auth),
                       "signature": Passkey.base64url(signature),
                       "userHandle": item.userHandle], nil)
        Vault.shared.used()
    }

    private func candidates(for request: Request) -> [VaultItem] {
        Vault.shared.passkeys(rpID: request.rpID, in: request.desk).filter { request.allowed.isEmpty || request.allowed.contains($0.credentialID) }
    }

    // MARK: A passkey kept on a phone

    /// Phone sign-ins on screen, by tab.
    private var phones: [String: PhoneSignIn] = [:]

    /// Whether what Kea has no passkey for goes to a phone. With Apple's permission the Mac does all of that itself.
    private static var phoneFirst: Bool { !usesApplePasskeys }

    /// Shows the QR code on the tab's window and waits for the phone. The caller has marked the tab busy.
    private func phone(_ ask: PhoneSignIn.Ask, id: Int, what: String, tab: WebTab) async -> PhoneSignIn.Outcome {
        guard let window = tab.webView.window else { return .cancelled }
        let phone = PhoneSignIn(ask, requestID: id)
        phones[tab.id] = phone
        lastAsked = what
        let outcome = await phone.run(in: window)
        if phones[tab.id] === phone { phones[tab.id] = nil }
        return outcome
    }

    /// A sign-in with a passkey Kea does not keep: on a phone, or (with Apple's permission) wherever the Mac finds it.
    private func elsewhere(_ request: Request, options: [String: Any], tab: WebTab) async {
        guard Self.phoneFirst else { passOn(request.reply); return }
        let client = Passkey.clientData(type: "webauthn.get", challenge: request.challenge, origin: request.origin)
        let ask = PhoneSignIn.Ask(what: .signIn(allowed: request.allowed.compactMap(Passkey.data(base64url:))), rpID: request.rpID,
                                  clientDataHash: Data(SHA256.hash(data: client)),
                                  wantsOwnerCheck: options["userVerification"] as? String != "discouraged")
        note("get #\(request.id) on \(request.host): no passkey in Kea for it: asking for a phone")
        switch await phone(ask, id: request.id, what: "phone sign-in for \(request.rpID)", tab: tab) {
        case .signedIn(let answer):
            guard stillOn(request.host, tab) else { request.reply(nil, "NotAllowedError: The page moved on."); return }
            // A phone leaves the passkey's id out when the site named just one.
            guard let id = answer.credentialID.map(Passkey.base64url) ?? (request.allowed.count == 1 ? request.allowed[0] : nil) else {
                request.reply(nil, "UnknownError: The phone did not say which passkey it used."); return
            }
            var out: [String: Any] = ["id": id,
                                      "clientDataJSON": Passkey.base64url(client),
                                      "authenticatorData": Passkey.base64url(answer.authenticatorData),
                                      "signature": Passkey.base64url(answer.signature),
                                      "attachment": "cross-platform"]
            if let handle = answer.userHandle { out["userHandle"] = Passkey.base64url(handle) }
            request.reply(out, nil)
        case .failed(let text, let pageError):
            AppModel.shared.toast(text)
            request.reply(nil, pageError)
        case .cancelled, .keepInKea, .created:
            request.reply(nil, "NotAllowedError: The sign-in was cancelled.")
        }
    }

    // MARK: Asking the user

    /// One question at a time, and after a real click or key in the page: except the first one a page asks, as in
    /// Safari. Google asks the moment its sign-in page opens, before any click. A page gets nothing either way until
    /// the user says yes with Touch ID or the vault's password.
    private func ready(_ tab: WebTab, reply: (Any?, String?) -> Void) -> Bool {
        if busy.contains(tab.id) { reply(nil, "NotAllowedError: Another passkey request is open."); return false }
        if !Self.testing || TestOff.has("clickpass"), Date().timeIntervalSince(tab.lastUserInput) > Self.inputWindow {
            guard !askedUnclicked.contains(tab.id) else {
                reply(nil, "NotAllowedError: Passkeys need a click on the page first."); return false
            }
            askedUnclicked.insert(tab.id)
        }
        return true
    }

    private func stillOn(_ host: String, _ tab: WebTab) -> Bool { tab.webView.url?.host?.lowercased() == host }

    private func label(_ item: VaultItem) -> String {
        item.username.isEmpty ? (item.displayName.isEmpty ? "your account" : item.displayName) : item.username
    }

    /// The user says yes: opening the vault counts when it was locked; otherwise Touch ID or the Mac's password.
    private func confirm(reason: String, unlockReason: String) async -> Bool {
        let vault = Vault.shared
        vault.start()
        if vault.state == .unlocked { return await Self.verify(reason) }
        return await VaultPrompt.ready(reason: unlockReason)
    }

    static var testing: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1"
        #else
        return false
        #endif
    }

    /// Touch ID, an Apple Watch, or the Mac's password.
    static func verify(_ reason: String) async -> Bool {
        shared.lastAsked = reason
        if testing { return true }
        let context = LAContext()
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
    }

    enum Choice { case item(VaultItem), elsewhere, none }

    /// One passkey is used as it is; with more, the user picks the account, or a passkey kept elsewhere.
    private func choose(_ items: [VaultItem], rpID: String, tab: WebTab) async -> Choice {
        if items.count == 1 || Self.testing { return items.first.map(Choice.item) ?? .none }
        guard let window = tab.webView.window else { return .none }
        let alert = NSAlert()
        alert.messageText = "Sign in to \(rpID) with a passkey"
        alert.informativeText = "Pick the account to use."
        alert.icon = NSImage(systemSymbolName: "person.badge.key.fill", accessibilityDescription: nil)
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26), pullsDown: false)
        popup.addItems(withTitles: items.map(label))
        alert.accessoryView = popup
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Use Another Device…")
        switch await alert.beginSheetModal(for: window) {
        case .alertFirstButtonReturn:
            return items.indices.contains(popup.indexOfSelectedItem) ? .item(items[popup.indexOfSelectedItem]) : .none
        case .alertThirdButtonReturn: return .elsewhere
        default: return .none
        }
    }

    // MARK: The page's side

    /// Put in each page before its own scripts: `navigator.credentials` asks Kea for passkeys first. When Kea has none
    /// for the site, the request goes to WebKit as before, and so do other kinds of credentials. Runs in the page's
    /// world; Kea trusts nothing it says about where it is.
    static let pageScript = """
        (() => {
          const bridge = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.keaPasskey;
          if (!bridge || window.top !== window) return;
          const toB64 = v => {
            const b = v instanceof ArrayBuffer ? new Uint8Array(v) : new Uint8Array(v.buffer, v.byteOffset, v.byteLength);
            let s = '';
            for (let i = 0; i < b.length; i++) s += String.fromCharCode(b[i]);
            return btoa(s).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/, '');
          };
          const fromB64 = s => {
            s = String(s).replace(/-/g, '+').replace(/_/g, '/');
            while (s.length % 4) s += '=';
            const t = atob(s), out = new Uint8Array(t.length);
            for (let i = 0; i < t.length; i++) out[i] = t.charCodeAt(i);
            return out.buffer;
          };
          const plain = v => {
            if (v instanceof ArrayBuffer || ArrayBuffer.isView(v)) return toB64(v);
            if (Array.isArray(v)) return v.map(plain);
            if (v && typeof v === 'object') { const o = {}; for (const k of Object.keys(v)) o[k] = plain(v[k]); return o; }
            return v;
          };
          const problem = e => {
            const text = String((e && e.message) || e || '');
            const at = text.indexOf(': ');
            return new DOMException(at > 0 ? text.slice(at + 2) : 'The request was not allowed.', at > 0 ? text.slice(0, at) : 'NotAllowedError');
          };
          let next = 0;
          const ask = (message, signal) => new Promise((resolve, reject) => {
            if (signal && signal.aborted) { reject(signal.reason || new DOMException('The request was stopped.', 'AbortError')); return; }
            const id = ++next;
            let done = false;
            if (signal) signal.addEventListener('abort', () => {
              if (done) return;
              done = true;
              bridge.postMessage({op: 'abort', id}).catch(() => {});
              reject(signal.reason || new DOMException('The request was stopped.', 'AbortError'));
            }, {once: true});
            bridge.postMessage(Object.assign({id}, message)).then(r => { if (!done) { done = true; resolve(r); } },
                                                                   e => { if (!done) { done = true; reject(problem(e)); } });
          });
          const credential = r => {
            const made = !!r.attestationObject;
            const ext = r.credProps ? {credProps: {rk: true}} : {};
            // Kea's own passkeys live in this browser; one on a phone says so, as sites show it differently.
            const transports = r.transports || ['internal'], attachment = r.attachment || 'platform';
            const algorithm = typeof r.algorithm === 'number' ? r.algorithm : -7;
            const response = made ? {
              clientDataJSON: fromB64(r.clientDataJSON), attestationObject: fromB64(r.attestationObject),
              getTransports: () => transports.slice(), getAuthenticatorData: () => fromB64(r.authenticatorData),
              getPublicKey: () => r.publicKey ? fromB64(r.publicKey) : null, getPublicKeyAlgorithm: () => algorithm,
            } : {
              clientDataJSON: fromB64(r.clientDataJSON), authenticatorData: fromB64(r.authenticatorData),
              signature: fromB64(r.signature), userHandle: r.userHandle ? fromB64(r.userHandle) : null,
            };
            const kind = made ? window.AuthenticatorAttestationResponse : window.AuthenticatorAssertionResponse;
            if (kind) Object.setPrototypeOf(response, kind.prototype);
            const json = made
              ? {clientDataJSON: r.clientDataJSON, attestationObject: r.attestationObject, authenticatorData: r.authenticatorData,
                 transports, publicKey: r.publicKey || undefined, publicKeyAlgorithm: algorithm}
              : {clientDataJSON: r.clientDataJSON, authenticatorData: r.authenticatorData, signature: r.signature, userHandle: r.userHandle || undefined};
            const out = {
              id: r.id, rawId: fromB64(r.id), type: 'public-key', authenticatorAttachment: attachment, response,
              getClientExtensionResults: () => ext,
              toJSON: () => ({id: r.id, rawId: r.id, type: 'public-key', authenticatorAttachment: attachment, clientExtensionResults: ext, response: json}),
            };
            if (window.PublicKeyCredential) Object.setPrototypeOf(out, PublicKeyCredential.prototype);
            return out;
          };
          const container = window.CredentialsContainer && CredentialsContainer.prototype;
          const realCreate = container && container.create, realGet = container && container.get;
          const passOn = (real, self, args) => real ? real.apply(self, args) : Promise.reject(new DOMException('Not supported.', 'NotSupportedError'));
          const create = function (options) {
            if (!options || !options.publicKey) return passOn(realCreate, this, arguments);
            const self = this, args = arguments;
            return ask({op: 'create', options: plain(options.publicKey)}, options.signal)
              .then(r => r && r.pass ? passOn(realCreate, self, args) : credential(r));
          };
          const get = function (options) {
            if (!options || !options.publicKey) return passOn(realGet, this, arguments);
            const self = this, args = arguments;
            return ask({op: 'get', options: plain(options.publicKey), mediation: options.mediation || 'optional'}, options.signal)
              .then(r => r && r.pass ? passOn(realGet, self, args).catch(e => {
                const quiet = !(e && e.name === 'NotAllowedError' && options.mediation !== 'conditional' && !(options.signal && options.signal.aborted));
                bridge.postMessage({op: 'macFailed', name: String(e && e.name), message: String(e && e.message).slice(0, 200), quiet}).catch(() => {});
                throw e;
              }) : credential(r));
          };
          if (container) {
            Object.defineProperty(container, 'create', {value: create, configurable: true, writable: true});
            Object.defineProperty(container, 'get', {value: get, configurable: true, writable: true});
          } else {
            Object.defineProperty(navigator, 'credentials', {value: {create, get, store: () => Promise.resolve(), preventSilentAccess: () => Promise.resolve()}, configurable: true});
          }
          // "Can you sign in with a passkey here?" Yes: Kea makes and keeps passkeys for any site, and most sites ask
          // before they offer to make one. (Answering no where Kea had none did not stop Google asking for a passkey
          // kept elsewhere at sign-in, and it hid the offer to make one in Kea.)
          const fixed = (name, value) => { try { Object.defineProperty(PublicKeyCredential, name, {value, configurable: true, writable: true}); } catch (e) {} };
          if (window.PublicKeyCredential) {
            const P = PublicKeyCredential;
            const realUV = P.isUserVerifyingPlatformAuthenticatorAvailable, realConditional = P.isConditionalMediationAvailable;
            const realCaps = P.getClientCapabilities;
            const native = f => f ? Promise.resolve(f.call(P)).catch(() => false) : Promise.resolve(false);
            const caps = () => bridge.postMessage({op: 'caps'}).catch(() => null);
            fixed('isUserVerifyingPlatformAuthenticatorAvailable', () => caps().then(k => (k && k.kea === true) || native(realUV)));
            fixed('isConditionalMediationAvailable', () => caps().then(k => (k && k.kea === true) || native(realConditional)));
            // The longer list of the same questions. The Mac answers yes to all of it, even while it refuses every
            // request from Kea. So where the Mac's passkeys are out of reach, say only what Kea does itself: its own
            // passkeys, and ones on a phone.
            const keaCan = ['conditionalGet', 'conditionalMediation', 'hybridTransport', 'passkeyPlatformAuthenticator', 'userVerifyingPlatformAuthenticator'];
            if (realCaps) fixed('getClientCapabilities', () => Promise.all([realCaps.call(P), caps()]).then(([all, k]) => {
              if (!all || !k || k.mac) return all;
              const out = {};
              for (const key of Object.keys(all)) out[key] = k.kea === true && keaCan.includes(key);
              return out;
            }));
          }
        })();
        """
}

/// Passes passkey requests from a tab's page to Kea, and Kea's answer back.
final class PasskeyBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var tab: WebTab?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        MainActor.assumeIsolated {
            guard let tab else { replyHandler(nil, "NotAllowedError: The tab is gone."); return }
            Passkeys.shared.handle(message, tab: tab) { value, error in replyHandler(value, error) }
        }
    }
}
