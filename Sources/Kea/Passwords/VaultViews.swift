import AppKit
import KeaCore
import SwiftUI

/// Settings › Passwords: the vault. Set a master password, unlock it, and keep logins, cards and notes.
struct PasswordsPane: View {
    private let vault = Vault.shared
    /// The vault was open while this page was here, so a locked one now means it locked itself again.
    /// This page lives on after Settings is closed: it must not ask for Touch ID each time that happens.
    @State private var wasOpen = false

    var body: some View {
        Group {
            switch vault.state {
            case .none: VaultSetupView()
            case .locked: VaultLockedView(asks: !wasOpen)
            case .unlocked: VaultBrowser().onAppear { wasOpen = true }
            }
        }
        .onAppear { vault.start() }
    }
}

// MARK: Making the vault

private struct VaultSetupView: View {
    private let vault = Vault.shared
    private let app = AppModel.shared
    @State private var password = ""
    @State private var again = ""
    @State private var problem: String?
    @State private var earlier = 0

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 14) {
            Image(systemName: "lock.shield.fill").font(.system(size: 44)).foregroundStyle(.tint)
            Text("Protect Your Passwords").font(.title2.weight(.semibold))
            Text("Kea keeps passwords, passkeys, cards, addresses and notes in a vault locked with your master password. Only you can open it, and Kea cannot get the master password back if you forget it.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
            if earlier > 0 {
                Text("Your \(earlier) saved passwords move into the vault.").font(.callout)
            }
            VStack(spacing: 8) {
                SecureField("Master password", text: $password).textFieldStyle(.roundedBorder)
                SecureField("Type it again", text: $again).textFieldStyle(.roundedBorder).onSubmit(create)
                StrengthLine(password: password)
            }
            .frame(width: 300)
            if Vault.canUseTouchID {
                Toggle("Unlock with Touch ID", isOn: $app.settings.vaultTouchID).toggleStyle(.checkbox)
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            Button("Create Vault", action: create)
                .buttonStyle(BarButtonStyle(main: true))
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { earlier = Vault.legacyLogins().count }
    }

    private func create() {
        if let issue = VaultSetup.problem(password, again) { problem = issue; return }
        do {
            try vault.create(password: password)
            app.save()
            password = ""; again = ""
        } catch {
            problem = "The vault could not be saved."
        }
    }
}

/// How hard a password is to guess, in words and a short bar.
struct StrengthLine: View {
    let password: String

    var body: some View {
        let score = PasswordGenerator.strength(password)
        let words = ["Very weak", "Weak", "Fair", "Good", "Strong"]
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(0..<4, id: \.self) { i in
                    Capsule().fill(i < score ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary)).frame(height: 4)
                }
            }
            Text(password.isEmpty ? " " : words[score]).font(.caption).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(password.isEmpty ? "" : "Strength: \(words[score])")
    }
}

// MARK: Locked

private struct VaultLockedView: View {
    /// Asks for Touch ID by itself, once: only when the person has just come to this page.
    let asks: Bool
    private let vault = Vault.shared
    @State private var password = ""
    @State private var wrong = false
    @State private var asked = false

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("Passwords Are Locked").font(.title2.weight(.semibold))
            HStack {
                SecureField("Master password", text: $password).textFieldStyle(.roundedBorder).frame(width: 240).onSubmit(unlock)
                Button("Unlock", action: unlock).keyboardShortcut(.defaultAction).disabled(password.isEmpty)
            }
            if wrong { Text("That master password is not right.").font(.callout).foregroundStyle(.red) }
            if vault.touchIDReady {
                Button { Task { _ = await vault.unlockWithTouchID() } } label: { Label("Unlock with Touch ID", systemImage: "touchid") }
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            guard asks, !asked, vault.touchIDReady else { return }
            asked = true
            _ = await vault.unlockWithTouchID()
        }
    }

    private func unlock() {
        wrong = !vault.unlock(password: password)
        if !wrong { password = "" }
    }
}

// MARK: Open

private enum VaultFilter: String, CaseIterable, Identifiable {
    case all, logins, passkeys, cards, addresses, notes, favourites, weak, reused
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All Items"
        case .logins: "Logins"
        case .passkeys: "Passkeys"
        case .cards: "Cards"
        case .addresses: "Addresses"
        case .notes: "Secure Notes"
        case .favourites: "Favourites"
        case .weak: "Weak Passwords"
        case .reused: "Reused Passwords"
        }
    }
}

private struct VaultBrowser: View {
    private let vault = Vault.shared
    @State private var search = ""
    @State private var filter = VaultFilter.all
    @State private var selected: String?
    @State private var draft: VaultItem?
    @State private var settingsOpen = false

    var body: some View {
        let shown = list()
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Search the vault", text: $search, prompt: Text("Search"))
                    .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 200)
                Picker("Show", selection: $filter) {
                    ForEach(VaultFilter.allCases) { f in Text(label(f)).tag(f) }
                }
                .labelsHidden().fixedSize()
                Spacer()
                Menu {
                    Button("New Login") { start(.login) }
                    Button("New Card") { start(.card) }
                    Button("New Address") { start(.address) }
                    Button("New Secure Note") { start(.note) }
                } label: { Image(systemName: "plus") }
                .menuStyle(.button).buttonStyle(IconButtonStyle(tint: .primary, size: 24, iconSize: 12)).menuIndicator(.hidden).fixedSize()
                .help("Add an item")
                Button { vault.lock() } label: { Image(systemName: "lock.fill") }
                    .buttonStyle(IconButtonStyle(tint: .primary, size: 24, iconSize: 12)).help("Lock Now")
            }
            .padding(10)
            Divider()
            HStack(spacing: 0) {
                List(shown, selection: $selected) { item in VaultRow(item: item).tag(item.id) }
                    .listStyle(.sidebar)
                    .frame(width: 240)
                Divider()
                Group {
                    if let draft {
                        VaultEditor(item: draft, isNew: true) { saved in
                            if let saved { vault.save(saved); selected = saved.id }
                            self.draft = nil
                        }
                    } else if let id = selected, let item = vault.items.first(where: { $0.id == id }) {
                        VaultDetail(item: item).id(item.id)
                    } else {
                        Text(vault.items.isEmpty ? "Your vault is empty. Add an item with +, or import from another browser."
                                                 : "Pick an item.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(30)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack(spacing: 12) {
                Button { settingsOpen = true } label: { Label("Vault Settings", systemImage: "gearshape.fill") }
                    .buttonStyle(BarButtonStyle(small: true))
                    .popover(isPresented: $settingsOpen, arrowEdge: .top) { VaultSettings().frame(width: 380) }
                Menu {
                    Button("From Another Browser…") { BrowserImport.open() }
                    Button("Passwords File (.csv)…") { BrowserImport.choosePasswordsFile() }
                    if PasswordsImport.offered { Button("From Apple Passwords, with Passkeys…") { PasswordsImport.explain() } }
                } label: {
                    HStack(spacing: 4) { Text("Import"); Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
                }
                .menuStyle(.button).buttonStyle(BarButtonStyle(small: true)).menuIndicator(.hidden).fixedSize()
                Spacer()
                Text("\(vault.items.count == 1 ? "1 item" : "\(vault.items.count) items") · locked with AES-256").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        // Test runs pick an item ("id") or start a new one ("new:address") the way a click would.
        .onReceive(NotificationCenter.default.publisher(for: VaultBrowser.testPick)) { note in
            guard let what = note.object as? String else { return }
            if what.hasPrefix("new:"), let kind = VaultItem.Kind(rawValue: String(what.dropFirst(4))) { start(kind) }
            else { draft = nil; selected = what }
        }
    }

    static let testPick = Notification.Name("kea.vault.testPick")

    private func label(_ f: VaultFilter) -> String {
        switch f {
        case .weak: "\(f.title) (\(vault.weak.count))"
        case .reused: "\(f.title) (\(vault.reused.count))"
        default: f.title
        }
    }

    private func list() -> [VaultItem] {
        let base: [VaultItem] = switch filter {
        case .all: vault.items
        case .logins: vault.items.filter { $0.kind == .login }
        case .passkeys: vault.items.filter { $0.kind == .passkey }
        case .cards: vault.items.filter { $0.kind == .card }
        case .addresses: vault.items.filter { $0.kind == .address }
        case .notes: vault.items.filter { $0.kind == .note }
        case .favourites: vault.items.filter(\.favourite)
        case .weak: vault.weak
        case .reused: vault.reused
        }
        let found = search.isEmpty ? base : base.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.username.localizedCaseInsensitiveContains(search)
                || $0.sites.contains { $0.localizedCaseInsensitiveContains(search) }
                || $0.street.localizedCaseInsensitiveContains(search) || $0.city.localizedCaseInsensitiveContains(search)
                || $0.fullName.localizedCaseInsensitiveContains(search)
        }
        return found.sorted { ($0.favourite ? 0 : 1, $0.name.lowercased()) < ($1.favourite ? 0 : 1, $1.name.lowercased()) }
    }

    private func start(_ kind: VaultItem.Kind) {
        selected = nil
        var item = VaultItem(kind: kind, name: "")
        if kind == .login { item.password = PasswordGenerator.make() }
        draft = item
    }
}

private struct VaultRow: View {
    let item: VaultItem

    var body: some View {
        HStack(spacing: 9) {
            VaultIcon(item: item, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name.isEmpty ? "No name" : item.name).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if item.favourite { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        switch item.kind {
        case .login: item.username.isEmpty ? (item.sites.first ?? "") : item.username
        case .card: item.number.isEmpty ? "Card" : "•••• " + item.number.filter(\.isNumber).suffix(4)
        case .note: item.notes.split(separator: "\n").first.map(String.init) ?? "Secure note"
        case .address: item.addressSummary.isEmpty ? "Address" : item.addressSummary
        case .passkey: item.username.isEmpty ? "Passkey" : "Passkey · \(item.username)"
        }
    }
}

struct VaultIcon: View {
    let item: VaultItem
    var size: CGFloat = 20

    var body: some View {
        switch item.kind {
        case .login:
            if let site = item.sites.first { SiteIcon(site: site, size: size) }
            else { symbol("key.fill") }
        case .card: symbol("creditcard.fill")
        case .note: symbol("note.text")
        case .address: symbol("house.fill")
        case .passkey: symbol("person.badge.key.fill")
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: size * 0.6, weight: .semibold)).foregroundStyle(.secondary).frame(width: size, height: size)
    }
}

// MARK: One item

private struct VaultDetail: View {
    private let vault = Vault.shared
    let item: VaultItem
    @State private var editing = false
    @State private var shown: Set<String> = []
    @State private var confirmDelete = false

    var body: some View {
        if editing {
            VaultEditor(item: item, isNew: false) { saved in
                if let saved { vault.save(saved) }
                editing = false
            }
        } else {
            Form {
                Section {
                    HStack(spacing: 12) {
                        VaultIcon(item: item, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name.isEmpty ? "No name" : item.name).font(.title3.weight(.semibold))
                            Text(kindName).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { var next = item; next.favourite.toggle(); vault.save(next) } label: {
                            Image(systemName: item.favourite ? "star.fill" : "star")
                        }
                        .buttonStyle(IconButtonStyle(tint: .primary, size: 24, iconSize: 12)).help(item.favourite ? "Remove from Favourites" : "Add to Favourites")
                        Button("Edit") { editing = true }
                    }
                }
                switch item.kind {
                case .login: login
                case .card: card
                case .address: address
                case .passkey: passkey
                case .note: EmptyView()
                }
                if item.kind != .note {
                    Section { LabeledContent("Use in", value: VaultDesks.name(of: item.desk)) }
                }
                if !item.notes.isEmpty {
                    Section(item.kind == .note ? "Note" : "Notes") { Text(item.notes).textSelection(.enabled) }
                }
                if !item.history.isEmpty {
                    Section("Earlier Passwords") {
                        ForEach(Array(item.history.enumerated()), id: \.offset) { index, old in
                            secret("Changed \(old.changed.formatted(date: .abbreviated, time: .omitted))", old.password, key: "h\(index)", what: "the old password")
                        }
                    }
                }
                Section {
                    LabeledContent("Changed", value: item.updated.formatted(date: .abbreviated, time: .shortened))
                    Button("Delete…") { confirmDelete = true }
                }
            }
            .formStyle(.grouped)
            .confirmationDialog("Delete “\(item.name)”?", isPresented: $confirmDelete) {
                Button("Delete") { vault.delete(item) }.keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            } message: { Text("It cannot be brought back.") }
        }
    }

    private var kindName: String {
        switch item.kind { case .login: "Login"; case .card: "Card"; case .note: "Secure Note"; case .address: "Address"; case .passkey: "Passkey" }
    }

    @ViewBuilder private var login: some View {
        Section {
            if !item.username.isEmpty {
                LabeledContent("User name") {
                    HStack {
                        Text(item.username).textSelection(.enabled)
                        Button { vault.copy(item.username, "the user name") } label: { Image(systemName: "doc.on.doc.fill") }.buttonStyle(IconButtonStyle(tint: .primary, size: 24, iconSize: 12)).help("Copy")
                    }
                }
            }
            if !item.password.isEmpty {
                secret("Password", item.password, key: "password", what: "the password")
                LabeledContent("Strength") { StrengthLine(password: item.password).frame(width: 160) }
            }
            if let setup = TOTP.setup(item.totp) {
                LabeledContent("Two-factor code") {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let code = TOTP.code(setup, at: context.date)
                        HStack {
                            Text("\(code.prefix(3)) \(code.dropFirst(3))").font(.system(.body, design: .monospaced)).textSelection(.enabled)
                            Text("\(TOTP.remaining(setup, at: context.date)) s").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            Button { vault.copy(TOTP.code(setup), "the 2FA code") } label: { Image(systemName: "doc.on.doc.fill") }.buttonStyle(IconButtonStyle(tint: .primary, size: 24, iconSize: 12)).help("Copy")
                        }
                    }
                }
            }
        }
        if !item.sites.isEmpty {
            Section("Sites") {
                ForEach(item.sites, id: \.self) { site in
                    HStack {
                        SiteIcon(site: site)
                        Text(site)
                        Spacer()
                        Button("Open") { if let url = URL(string: "https://\(site)") { AppModel.shared.browser.newTab(url: url); AppModel.shared.browser.window?.makeKeyAndOrderFront(nil) } }
                    }
                }
            }
        }
    }

    @ViewBuilder private var card: some View {
        Section {
            if !item.cardholder.isEmpty { LabeledContent("Name on card", value: item.cardholder) }
            if !item.number.isEmpty { secret("Number", item.number, key: "number", what: "the card number") }
            if !item.expiryMonth.isEmpty || !item.expiryYear.isEmpty { LabeledContent("Expires", value: "\(item.expiryMonth)/\(item.expiryYear)") }
            if !item.code.isEmpty { secret("Security code", item.code, key: "code", what: "the security code") }
        }
    }

    @ViewBuilder private var address: some View {
        Section {
            if !item.fullName.isEmpty { plain("Name", item.fullName) }
            if !item.organization.isEmpty { plain("Company", item.organization) }
            if !item.street.isEmpty { plain("Street", item.streetLines.joined(separator: "\n")) }
            if !item.city.isEmpty { plain("City", item.city) }
            if !item.region.isEmpty { plain("State or region", item.region) }
            if !item.postcode.isEmpty { plain("Postcode", item.postcode) }
            if !item.country.isEmpty { plain("Country", item.country) }
        }
        if !item.phone.isEmpty || !item.email.isEmpty {
            Section {
                if !item.phone.isEmpty { plain("Phone", item.phone) }
                if !item.email.isEmpty { plain("Email", item.email) }
            }
        }
    }

    @ViewBuilder private var passkey: some View {
        Section {
            if let site = item.sites.first {
                LabeledContent("Site") { HStack(spacing: 6) { SiteIcon(site: site); Text(site) } }
            }
            if !item.username.isEmpty { plain("Account", item.username) }
            if !item.displayName.isEmpty, item.displayName != item.username { plain("Shown as", item.displayName) }
            LabeledContent("Made", value: item.created.formatted(date: .abbreviated, time: .shortened))
        } footer: {
            Text("You sign in to this site with Touch ID or your Mac’s password. The key itself never leaves Kea’s vault, and the site never sees it.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func plain(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(value).textSelection(.enabled).multilineTextAlignment(.trailing) }
    }

    private func secret(_ title: String, _ value: String, key: String, what: String) -> some View {
        LabeledContent(title) {
            HStack {
                Text(shown.contains(key) ? value : String(repeating: "•", count: min(max(value.count, 8), 16)))
                    .font(.system(.body, design: .monospaced)).textSelection(.enabled).lineLimit(1)
                Button { if shown.contains(key) { shown.remove(key) } else { shown.insert(key) } } label: {
                    Image(systemName: shown.contains(key) ? "eye.slash.fill" : "eye.fill")
                }
                .buttonStyle(IconButtonStyle(tint: .primary, size: 24, iconSize: 12)).help(shown.contains(key) ? "Hide" : "Show")
                Button { vault.copy(value, what) } label: { Image(systemName: "doc.on.doc.fill") }.buttonStyle(IconButtonStyle(tint: .primary, size: 24, iconSize: 12)).help("Copy")
            }
        }
    }
}

/// Adding or changing an item.
private struct VaultEditor: View {
    @State var item: VaultItem
    let isNew: Bool
    let done: (VaultItem?) -> Void
    @State private var sites = ""
    @State private var reveal = false
    @State private var making = false

    init(item: VaultItem, isNew: Bool, done: @escaping (VaultItem?) -> Void) {
        _item = State(initialValue: item)
        _sites = State(initialValue: item.sites.joined(separator: ", "))
        self.isNew = isNew
        self.done = done
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $item.name, prompt: Text(namePrompt))
            }
            switch item.kind {
            case .login:
                Section {
                    TextField("User name", text: $item.username)
                    LabeledContent("Password") {
                        HStack {
                            Group {
                                if reveal { TextField("Password", text: passwordBinding) } else { SecureField("Password", text: passwordBinding) }
                            }
                            .labelsHidden().font(.system(.body, design: .monospaced))
                            Button { reveal.toggle() } label: { Image(systemName: reveal ? "eye.slash.fill" : "eye.fill") }.buttonStyle(IconButtonStyle(tint: .primary, size: 24, iconSize: 12)).help(reveal ? "Hide" : "Show")
                            Button { making = true } label: { Image(systemName: "wand.and.stars") }
                                .buttonStyle(IconButtonStyle(tint: .primary, size: 24, iconSize: 12)).help("Make a strong password")
                                .popover(isPresented: $making, arrowEdge: .bottom) {
                                    GeneratorView { made in passwordBinding.wrappedValue = made; reveal = true; making = false }.frame(width: 340)
                                }
                        }
                    }
                    LabeledContent("Strength") { StrengthLine(password: item.password).frame(width: 160) }
                    TextField("Sites", text: $sites, prompt: Text("github.com, gitlab.com"))
                    TextField("Two-factor secret", text: $item.totp, prompt: Text("The key or otpauth:// link from the site"))
                    if !item.totp.isEmpty, TOTP.setup(item.totp) == nil {
                        Text("That is not a two-factor key Kea can read.").font(.caption).foregroundStyle(.red)
                    }
                }
            case .card:
                Section {
                    TextField("Name on card", text: $item.cardholder)
                    TextField("Number", text: $item.number).font(.system(.body, design: .monospaced))
                    HStack {
                        TextField("Month", text: $item.expiryMonth, prompt: Text("MM"))
                        TextField("Year", text: $item.expiryYear, prompt: Text("YYYY"))
                    }
                    SecureField("Security code", text: $item.code)
                }
            case .address:
                Section {
                    TextField("First name", text: $item.givenName)
                    TextField("Last name", text: $item.familyName)
                    TextField("Company", text: $item.organization)
                }
                Section {
                    TextField("Street", text: $item.street, prompt: Text("One line each"), axis: .vertical).lineLimit(1...4)
                    TextField("City", text: $item.city)
                    TextField("State or region", text: $item.region)
                    TextField("Postcode", text: $item.postcode)
                    TextField("Country", text: $item.country)
                }
                Section {
                    TextField("Phone", text: $item.phone)
                    TextField("Email", text: $item.email)
                }
            case .passkey:
                Section {
                    LabeledContent("Site", value: item.sites.first ?? "")
                    LabeledContent("Account", value: item.username)
                }
            case .note:
                EmptyView()
            }
            if item.kind != .note {
                Section {
                    Picker("Use in", selection: deskBinding) {
                        Text("All Desks").tag("")
                        ForEach(VaultDesks.choices, id: \.id) { desk in Text(desk.name).tag(desk.id) }
                    }
                } footer: {
                    Text(item.kind == .address || item.kind == .card
                         ? "Kea offers it only in the desk you pick, so each desk keeps its own."
                         : "Kea offers it only in the desk you pick.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section(item.kind == .note ? "Note" : "Notes") {
                TextEditor(text: $item.notes).font(.body).frame(minHeight: item.kind == .note ? 160 : 60)
            }
            Section {
                HStack {
                    Spacer()
                    Button("Cancel") { done(nil) }.buttonStyle(BarButtonStyle()).keyboardShortcut(.cancelAction)
                    Button(isNew ? "Add" : "Save") { finish() }
                        .buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction)
                        .disabled(item.name.trimmingCharacters(in: .whitespaces).isEmpty && sites.isEmpty
                                  && (item.kind != .address || item.street.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
        }
        .formStyle(.grouped)
    }

    private var namePrompt: String {
        switch item.kind {
        case .login: "GitHub"
        case .card: "Personal Visa"
        case .address: "Home"
        case .passkey: item.sites.first ?? "Passkey"
        case .note: "Wi-Fi at home"
        }
    }

    /// The desk it is offered in; "" for every desk, and for a desk that is gone.
    private var deskBinding: Binding<String> {
        Binding(get: { VaultDesks.choices.contains { $0.id == item.desk } ? item.desk ?? "" : "" },
                set: { item.desk = $0.isEmpty ? nil : $0 })
    }

    /// Typing a new password keeps the old one in the item's history.
    private var passwordBinding: Binding<String> {
        Binding(get: { item.password }, set: { item.password = $0 })
    }

    private func finish() {
        var out = item
        if out.kind == .login {
            out.sites = sites.split(separator: ",").compactMap { Vault.site(of: $0.trimmingCharacters(in: .whitespaces)) }
            if out.name.trimmingCharacters(in: .whitespaces).isEmpty { out.name = out.sites.first ?? "Login" }
            // The password it had when the editor opened goes into its history.
            if !isNew, let before = Vault.shared.items.first(where: { $0.id == out.id }), before.password != out.password {
                let new = out.password
                out.password = before.password
                out.setPassword(new)
            }
        }
        if out.kind == .address, out.name.trimmingCharacters(in: .whitespaces).isEmpty {
            out.name = out.fullName.isEmpty ? (out.streetLines.first ?? "Address") : out.fullName
        }
        done(out)
    }
}

/// The desks a vault item can belong to.
@MainActor
enum VaultDesks {
    static var choices: [(id: String, name: String)] {
        AppModel.shared.desks.filter { !$0.isGhost }.map { ($0.id, $0.name) }
    }

    static func name(of id: String?) -> String {
        guard let id, let desk = choices.first(where: { $0.id == id }) else { return "All Desks" }
        return desk.name
    }
}

/// Makes a strong password: length and kinds of characters.
struct GeneratorView: View {
    let use: (String) -> Void
    @State private var options = PasswordGenerator.Options()
    @State private var made = PasswordGenerator.make()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(made).font(.system(size: 15, design: .monospaced)).textSelection(.enabled)
                .lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                .padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            StrengthLine(password: made)
            LabeledContent("Length: \(options.length)") {
                Slider(value: Binding(get: { Double(options.length) }, set: { options.length = Int($0) }), in: 8...64, step: 1)
            }
            HStack(spacing: 14) {
                Toggle("A–Z", isOn: $options.upper)
                Toggle("a–z", isOn: $options.lower)
                Toggle("0–9", isOn: $options.digits)
                Toggle("!@#", isOn: $options.symbols)
            }
            .toggleStyle(.checkbox)
            Toggle("Leave out look-alikes (0 O 1 l I)", isOn: $options.avoidAlike).toggleStyle(.checkbox)
            HStack {
                Button { made = PasswordGenerator.make(options) } label: { Label("New One", systemImage: "arrow.clockwise") }.buttonStyle(BarButtonStyle())
                Spacer()
                Button("Copy") { Vault.shared.copy(made, "the password") }.buttonStyle(BarButtonStyle())
                Button("Use") { use(made) }.buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .onChange(of: options) { _, next in made = PasswordGenerator.make(next) }
    }
}

/// How the vault locks and copies.
private struct VaultSettings: View {
    private let app = AppModel.shared
    @State private var current = ""
    @State private var new = ""
    @State private var again = ""
    @State private var message: String?

    var body: some View {
        @Bindable var app = app
        Form {
            Picker("Lock after", selection: $app.settings.vaultLockMinutes) {
                Text("1 minute").tag(1)
                Text("5 minutes").tag(5)
                Text("15 minutes").tag(15)
                Text("1 hour").tag(60)
                Text("4 hours").tag(240)
                Text("Only when Kea quits").tag(0)
            }
            Toggle("Lock when the Mac sleeps or locks", isOn: $app.settings.vaultLockOnSleep)
            Toggle("Offer to save cards and addresses after checkout", isOn: $app.settings.vaultOfferWallet)
            if Vault.canUseTouchID {
                Toggle("Unlock with Touch ID", isOn: $app.settings.vaultTouchID)
            }
            Picker("Clear copied passwords", selection: $app.settings.vaultClipboardSeconds) {
                Text("After 10 seconds").tag(10)
                Text("After 30 seconds").tag(30)
                Text("After 1 minute").tag(60)
                Text("Never").tag(0)
            }
            Section("Change Master Password") {
                SecureField("Current", text: $current)
                SecureField("New", text: $new)
                SecureField("New again", text: $again)
                HStack {
                    if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Change") { change() }.disabled(current.isEmpty || new.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: app.settings.vaultLockMinutes) { _, _ in app.save(); Vault.shared.used() }
        .onChange(of: app.settings.vaultLockOnSleep) { _, _ in app.save() }
        .onChange(of: app.settings.vaultOfferWallet) { _, _ in app.save() }
        .onChange(of: app.settings.vaultClipboardSeconds) { _, _ in app.save() }
        .onChange(of: app.settings.vaultTouchID) { _, on in app.save(); Vault.shared.setTouchID(on) }
    }

    private func change() {
        if let issue = VaultSetup.problem(new, again) { message = issue; return }
        if Vault.shared.changeMasterPassword(current: current, to: new) {
            message = "Changed."
            current = ""; new = ""; again = ""
        } else {
            message = "The current master password is not right."
        }
    }
}
