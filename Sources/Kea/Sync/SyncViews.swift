import AppKit
import KeaCore
import SwiftUI

/// Settings › Sync.
struct SyncPane: View {
    private let sync = SyncModel.shared
    private let app = AppModel.shared
    @State private var sheet: SyncSheet?
    @State private var ownServer = false
    @State private var working = false
    @State private var trouble: String?
    /// The question on screen, with what its red button does.
    @State private var asking: Ask?

    enum Ask: Identifiable {
        case off, erase, goBack
        var id: String {
            switch self {
            case .off: "off"
            case .erase: "erase"
            case .goBack: "back"
            }
        }
    }

    var body: some View {
        Form {
            if sync.on { on } else { off }
        }
        .formStyle(.grouped)
        #if DEBUG
        .onChange(of: sync.testSheet) { _, asked in
            Task {
                switch asked {
                case "add": sheet = .add
                case "join": sheet = .join
                case "type": sheet = .typeWords
                case "words": sheet = .words(await sync.testWords() ?? SyncSecret.new().words, .first)
                case "key": sheet = .newKey(without: sync.devices.first { !$0.isThis })
                default: sheet = nil
                }
            }
        }
        #endif
        .sheet(item: $sheet) { SyncSheetView(sheet: $0) { next in sheet = next } }
        .alert(title, isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { ask in
            Button(yes(ask), role: .destructive) { act(ask) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(detail($0)) }
    }

    // MARK: Off

    @ViewBuilder private var off: some View {
        @Bindable var sync = sync
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Keep your Macs the same").font(.headline)
                Text("Desks, pinned sites, bookmarks, boards, Nests, settings, plugins, history, passwords and mail accounts. No account to make, and it does not matter which Apple ID each Mac uses.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
            if let ended = sync.ended { Label(ended, systemImage: "info.circle.fill").foregroundStyle(.secondary) }
            if let trouble = trouble ?? sync.problem { Label(trouble, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary) }
        } footer: {
            Text("Everything is locked on this Mac before it is sent. The server keeps it for your other Macs, and can’t read any of it.")
        }
        Section {
            SyncRow(title: "This is my first Mac", text: "Starts sync here. You add the others after.") {
                if working { ProgressView().controlSize(.small) }
                Button("Turn On Sync") { turnOn() }.buttonStyle(.borderedProminent).disabled(working)
            }
            SyncRow(title: "Another Mac already syncs", text: "This one gets everything from it. What is here stays, and is added.") {
                Button("Add This Mac…", action: join).disabled(working)
            }
        }
        Section {
            DisclosureGroup("Use your own server", isExpanded: $ownServer) {
                TextField("Address", text: $sync.server, prompt: Text(SyncModel.usualServer))
                Text("The server is open source, in Kea’s own repo. Leave this empty for the usual one. Every Mac must use the same.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if let date = sync.backup.date { goBackSection(date) }
    }

    private func turnOn() {
        working = true
        trouble = nil
        Task {
            guard await SyncModel.owner("turn on sync") else { working = false; return }
            let secret = SyncSecret.new()
            trouble = await sync.turnOn(secret, joining: false)
            working = false
            if trouble == nil { sheet = .words(secret.words, .first) }
        }
    }

    private func join() {
        working = true
        trouble = nil
        Task {
            if await SyncModel.owner("share what is in Kea with your other Macs") { sheet = .join }
            working = false
        }
    }

    // MARK: On

    @ViewBuilder private var on: some View {
        @Bindable var sync = sync
        Section {
            HStack(spacing: 10) {
                Image(systemName: sync.problem == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 20)).frame(width: 24)
                    .foregroundStyle(sync.problem == nil ? Color.primary : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(sync.problem == nil ? "Sync is on" : "Sync is waiting")
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if sync.busy { ProgressView().controlSize(.small) }
                Button("Sync Now") { sync.syncNow() }.controlSize(.small).disabled(sync.busy)
            }
            ForEach(sync.report.held.sorted { $0.key < $1.key }, id: \.key) { kind, count in
                SyncRow(title: "\(SyncModel.words(kind, count)) are gone from this Mac", text: "That is a lot at once, so nothing was deleted on your other Macs yet.") {
                    Button("Bring Back") { sync.bringBack(kind) }.controlSize(.small)
                    Button("Delete Everywhere") { sync.allowDeletes(kind) }.controlSize(.small)
                }
            }
            if let trouble { Label(trouble, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary) }
        }
        Section {
            ForEach(sync.devices) { device in
                HStack(spacing: 10) {
                    Image(systemName: "laptopcomputer").frame(width: 24).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(device.name)
                        Text(device.isThis ? "This Mac" : "Last used \(Self.day(device.seen))").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !device.isThis { Button("Remove…") { trouble = nil; sheet = .newKey(without: device) }.controlSize(.small).disabled(working) }
                }
            }
            HStack(spacing: 10) {
                Image(systemName: "plus.circle.fill").frame(width: 24).foregroundStyle(.secondary)
                SyncRow(title: "Another Mac", text: "On that Mac, open Settings › Sync and choose Add This Mac. If sync is already on there, turn it off first.") {
                    Button("Add a Mac…") { sheet = .add }.controlSize(.small)
                }
            }
        } header: { Text("Your Macs") }
        Section {
            Toggle(isOn: $sync.config.passwords) {
                Text("Passwords, cards and passkeys")
                Text("Sent and received while the vault is open. Each Mac keeps its own master password.")
            }
            if PasswordsWaiting.count > 0 {
                SyncRow(title: "\(PasswordsWaiting.words(PasswordsWaiting.count)) from your other Mac",
                        text: Vault.shared.state == .none ? "Choose a master password for this Mac to get them." : "Unlock your passwords to get them.") {
                    Button(PasswordsWaiting.verb) { PasswordsWaiting.get() }.controlSize(.small)
                }
            }
            Toggle(isOn: $sync.config.mail) {
                Text("Mail accounts, rules and signatures")
                Text("Each Mac fetches the mail itself. Accounts with a Google, Microsoft or Fastmail sign-in ask you to sign in once on each Mac.")
            }
            Toggle(isOn: $sync.config.history) {
                Text("History")
                Text("The pages of the last 90 days.")
            }
            Toggle(isOn: $sync.config.tabs) {
                Text("Show this Mac’s tabs on the others")
                Text("As a list in their sidebar. Nothing opens or closes by itself.")
            }
        } header: { Text("What Syncs") } footer: {
            Text("Desks, pins, bookmarks, boards, Nests, settings, looks, plugins and routines always do. Website sign-ins, Ghost Mode and downloads never leave a Mac.")
        }
        .onChange(of: sync.config.passwords) { _, _ in sync.syncNow() }
        .onChange(of: sync.config.mail) { _, _ in sync.syncNow() }
        .onChange(of: sync.config.history) { _, _ in sync.syncNow() }
        .onChange(of: sync.config.tabs) { _, _ in sync.syncNow() }
        Section {
            SyncRow(title: "Recovery words", text: "24 words that bring everything back if you lose every Mac.") {
                Button("Show…") { showWords() }.controlSize(.small)
            }
            SyncRow(title: "New key", text: "Makes new recovery words and locks out everyone else. For when a Mac or the words got into other hands.") {
                Button("Make New…") { trouble = nil; sheet = .newKey(without: nil) }.controlSize(.small).disabled(working)
            }
            if sync.report.limit > 0 {
                LabeledContent("Space used") {
                    Text("\(Self.size(sync.report.bytes)) of \(Self.size(sync.report.limit))").monospacedDigit()
                }
            }
            if sync.report.tooBig > 0 { Text("\(sync.report.tooBig) \(sync.report.tooBig == 1 ? "thing is" : "things are") too big to sync and stay on this Mac.").foregroundStyle(.secondary) }
            if sync.report.noRoom > 0 { Text("There is no room for \(sync.report.noRoom) more \(sync.report.noRoom == 1 ? "thing" : "things"). They stay on this Mac.").foregroundStyle(.secondary) }
            if !sync.config.server.isEmpty { LabeledContent("Server", value: sync.config.server) }
        }
        if let date = sync.backup.date { goBackSection(date) }
        Section {
            SyncRow(title: "Stop syncing this Mac", text: "Everything stays here and on your other Macs. Do this first if you want to add this Mac to another one.") {
                Button("Turn Off…") { asking = .off }.controlSize(.small).disabled(working)
            }
            SyncRow(title: "Stop everywhere", text: "Turns sync off on every Mac and erases the server’s copy.") {
                Button("Erase…") { asking = .erase }.controlSize(.small).disabled(working)
            }
        }
    }

    private var status: String {
        if let problem = sync.problem { return problem }
        guard let last = sync.config.last else { return "Sending what is on this Mac…" }
        let ago = Date().timeIntervalSince(last)
        return ago < 60 ? "Everything is up to date" : "Last synced \(last.formatted(.relative(presentation: .named)))"
    }

    private static func day(_ date: Date) -> String {
        let days = Calendar.current.dateComponents([.day], from: date, to: Date()).day ?? 0
        return days < 1 ? "today" : days == 1 ? "yesterday" : "\(days) days ago"
    }

    private static func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    private func showWords() {
        Task {
            if let secret = await sync.secret(because: "show the recovery words") { sheet = .words(secret.words, .again) }
        }
    }

    private func goBackSection(_ date: Date) -> some View {
        Section {
            SyncRow(title: "Copy from before this Mac joined", text: date.formatted(date: .abbreviated, time: .shortened)) {
                Button("Delete Copy") { sync.backup.forget(); trouble = nil; working.toggle(); working.toggle() }.controlSize(.small)
                Button("Go Back…") { asking = .goBack }.controlSize(.small)
            }
        }
    }

    // MARK: Questions

    private var title: String {
        switch asking {
        case .off: "Stop syncing this Mac?"
        case .erase: "Turn sync off on every Mac?"
        case .goBack: "Go back to before this Mac joined?"
        case nil: ""
        }
    }

    private func detail(_ ask: Ask) -> String {
        switch ask {
        case .off: "What is on this Mac stays. Changes here no longer reach your other Macs."
        case .erase: "The server’s copy is erased and can’t be brought back. Every Mac keeps what it has now."
        case .goBack: "Desks, settings, plugins, passwords, mail accounts and history go back to how they were. Changes since then are lost on this Mac. Your other Macs keep theirs. Kea restarts."
        }
    }

    private func yes(_ ask: Ask) -> String {
        switch ask {
        case .off: "Turn Off"
        case .erase: "Erase and Turn Off"
        case .goBack: "Go Back"
        }
    }

    private func act(_ ask: Ask) {
        working = true
        trouble = nil
        Task {
            switch ask {
            case .off: trouble = await sync.turnOff()
            case .erase: trouble = await sync.turnOff(erase: true)
            case .goBack:
                _ = await sync.turnOff()
                sync.backup.goBack()
            }
            working = false
        }
    }
}

/// A row with a title, a line under it, and its buttons at the end.
private struct SyncRow<Buttons: View>: View {
    let title: String
    let text: String
    @ViewBuilder var buttons: Buttons

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            buttons
        }
    }
}

// MARK: - Sheets

enum SyncSheet: Identifiable {
    /// The recovery words. `first`: right after sync was turned on.
    case words([String], Words)
    /// This Mac is new: it shows a code.
    case join
    /// This Mac is new: the 24 words are typed.
    case typeWords
    /// This Mac syncs already: the other one's code is typed.
    case add
    /// A new key for the Macs that stay, without one of them or without anyone.
    case newKey(without: SyncModel.Device?)

    enum Words { case first, again, new }

    var id: String {
        switch self {
        case .words: "words"
        case .join: "join"
        case .typeWords: "type"
        case .add: "add"
        case .newKey: "key"
        }
    }
}

struct SyncSheetView: View {
    let sheet: SyncSheet
    let go: (SyncSheet?) -> Void

    var body: some View {
        Group {
            switch sheet {
            case .words(let words, let why): WordsSheet(words: words, why: why) { go(nil) }
            case .join: JoinSheet(go: go)
            case .typeWords: TypeWordsSheet(go: go)
            case .add: AddSheet { go(nil) }
            case .newKey(let device): NewKeySheet(without: device, go: go)
            }
        }
        .frame(width: 460)
        .padding(24)
    }
}

private struct SheetTitle: View {
    let title: String
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.title2.weight(.semibold))
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WordsSheet: View {
    let words: [String]
    let why: SyncSheet.Words
    let done: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SheetTitle(title: why == .first ? "Sync is on. Keep these words" : why == .new ? "Keep your new words" : "Recovery words",
                       text: (why == .new ? "The old words no longer work. " : "") + "Write them down or keep them in a safe place. They bring everything back if you lose every Mac. Anyone who has them can read what you sync, so do not share them.")
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                ForEach(0..<8, id: \.self) { row in
                    GridRow {
                        ForEach(0..<3, id: \.self) { column in
                            let at = column * 8 + row
                            if words.indices.contains(at) {
                                HStack(spacing: 8) {
                                    Text("\(at + 1)").foregroundStyle(.secondary).monospacedDigit().frame(width: 20, alignment: .trailing)
                                    Text(words[at]).fontWeight(.medium).textSelection(.enabled)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
            .padding(14)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            HStack {
                Button(copied ? "Copied" : "Copy") {
                    let board = NSPasteboard.general
                    // For this Mac only: they do not go to an iPhone or another Mac nearby.
                    board.prepareForNewContents(with: .currentHostOnly)
                    board.setString(words.joined(separator: " "), forType: .string)
                    // Clipboard keepers leave out what is marked as secret.
                    board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                    let count = board.changeCount
                    copied = true
                    // They open everything, so they never stay there, whatever is set for passwords.
                    Task {
                        try? await Task.sleep(for: .seconds(60))
                        if board.changeCount == count { board.clearContents() }
                        copied = false
                    }
                }
                if copied { Text("They leave the clipboard in a minute.").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button(why == .again ? "Done" : "I Kept Them", action: done).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// Six digits, large and apart, to compare with the other screen.
private struct Digits: View {
    let text: String
    var body: some View {
        Text(text.prefix(3) + " " + text.suffix(3))
            .font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit().kerning(3)
            .frame(maxWidth: .infinity).padding(.vertical, 18)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityLabel(text.map(String.init).joined(separator: " "))
    }
}

/// On the new Mac: its code, then the digits, then everything comes in.
private struct JoinSheet: View {
    let go: (SyncSheet?) -> Void
    private let sync = SyncModel.shared
    @State private var step = Step.starting
    @State private var guest: SyncPairing.Guest?
    @State private var answer: CheckedContinuation<Bool, Never>?
    @State private var task: Task<Void, Never>?

    enum Step: Equatable { case starting, code(String), digits(String), waiting, filling, done, failed(String) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch step {
            case .starting, .code:
                SheetTitle(title: "Type this on your other Mac", text: "On that Mac, open Kea’s Settings › Sync and choose Add a Mac. The code works for \(SyncPairing.minutes) minutes.")
                Group {
                    if case .code(let code) = step { Text(SyncPairing.shown(code)).textSelection(.enabled) } else { Text("····-····").foregroundStyle(.tertiary) }
                }
                .font(.system(size: 34, weight: .semibold, design: .monospaced)).kerning(2)
                .frame(maxWidth: .infinity).padding(.vertical, 18)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                buttons { Button("Use the 24 Words…") { stop(); go(.typeWords) } } main: { Button("Cancel") { stop(); go(nil) }.keyboardShortcut(.cancelAction) }
            case .digits(let digits):
                SheetTitle(title: "Same digits on both Macs?", text: "Your other Mac shows six digits too. Only go on if they are the same.")
                Digits(text: digits)
                buttons { Button("They Differ") { reply(false) } } main: { Button("They Match") { reply(true); step = .waiting }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
            case .waiting:
                busy("Press They Match on your other Mac too", "Then this Mac gets the key.")
                buttons {} main: { Button("Cancel") { stop(); go(nil) }.keyboardShortcut(.cancelAction) }
            case .filling:
                busy("Getting your things", "Kea keeps a copy of how this Mac was, so you can go back.")
            case .done:
                if PasswordsWaiting.count > 0 {
                    SheetTitle(title: "One more step for your passwords", text: "Everything else is arriving now. "
                        + (Vault.shared.state == .none ? "For \(PasswordsWaiting.words(PasswordsWaiting.count)), this Mac needs a master password of its own."
                                                       : "Unlock the vault here to get \(PasswordsWaiting.words(PasswordsWaiting.count))."))
                    buttons { Button("Later") { go(nil) }.keyboardShortcut(.cancelAction) } main: {
                        Button(PasswordsWaiting.verb) { go(nil); PasswordsWaiting.get() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    }
                } else {
                    SheetTitle(title: "This Mac is in sync", text: "Your things are arriving now.")
                    buttons {} main: { Button("Done") { go(nil) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
                }
            case .failed(let why):
                SheetTitle(title: "This Mac was not added", text: why)
                buttons { Button("Cancel") { go(nil) }.keyboardShortcut(.cancelAction) } main: { Button("Try Again") { begin() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
            }
        }
        .onAppear(perform: begin)
        .onDisappear(perform: stop)
    }

    private func busy(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetTitle(title: title, text: text)
            ProgressView().controlSize(.small)
        }
    }

    private func buttons(@ViewBuilder _ other: () -> some View, @ViewBuilder main: () -> some View) -> some View {
        HStack { other(); Spacer(); main() }
    }

    private func reply(_ same: Bool) { answer?.resume(returning: same); answer = nil }

    private func stop() {
        reply(false)
        task?.cancel()
        // Whoever typed the code is told at once, not after a wait.
        if step != .done, step != .filling, let guest { Task { await guest.stop() } }
        guest = nil
    }

    private func begin() {
        stop()
        step = .starting
        let one = SyncPairing.Guest(name: sync.deviceName, meeting: sync.http())
        guest = one
        task = Task {
            step = .code(one.code)
            do {
                let (secret, _) = try await one.join { digits in
                    await withCheckedContinuation { next in Task { @MainActor in answer = next; step = .digits(digits) } }
                }
                step = .filling
                if let problem = await sync.turnOn(secret, joining: true) { step = .failed(problem) } else { step = .done }
            } catch is CancellationError {} catch { if !Task.isCancelled { step = .failed(Self.words(error)) } }
        }
    }

    static func words(_ error: Error) -> String {
        switch error {
        case SyncPairing.Problem.noSuchCode: "No Mac waits under this code. Check the letters, and that both Macs use the same server."
        case SyncPairing.Problem.ranOut: "The code ran out. Start again to get a new one."
        case SyncPairing.Problem.stopped: "The other Mac stopped."
        case SyncPairing.Problem.broken: "The digits did not match, so nothing was sent. Start again."
        case let error as SyncError: error.text
        default: "Something went wrong. Try again."
        }
    }
}

/// On the Mac that syncs already: the new one's code, the digits, and the key goes over.
private struct AddSheet: View {
    let done: () -> Void
    private let sync = SyncModel.shared
    @State private var typed = ""
    @State private var step = Step.typing
    @State private var host: SyncPairing.Host?
    @State private var trouble: String?
    @FocusState private var focused: Bool

    enum Step { case typing, looking, digits, sending, done }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch step {
            case .typing, .looking:
                SheetTitle(title: "Add a Mac", text: "On the new Mac, open Kea’s Settings › Sync and choose Add This Mac. It shows eight letters. If sync is already on there, turn it off first.")
                TextField("Code", text: $typed, prompt: Text("ABCD-EFGH"))
                    .font(.system(size: 24, weight: .semibold, design: .monospaced))
                    .textFieldStyle(.roundedBorder).labelsHidden().multilineTextAlignment(.center)
                    .focused($focused).disabled(step == .looking)
                    .onSubmit(look)
                if let trouble { Text(trouble).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    if step == .looking { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Cancel") { done() }.keyboardShortcut(.cancelAction)
                    Button("Next", action: look).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(SyncPairing.read(typed) == nil || step == .looking)
                }
            case .digits, .sending:
                SheetTitle(title: "Same digits on both Macs?", text: "“\(host?.guest ?? "")” shows six digits too. Only go on if they are the same: it gets everything you sync.")
                Digits(text: host?.digits ?? "")
                HStack {
                    Button("They Differ") { stop(); done() }
                    if step == .sending { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("They Match", action: give).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(step == .sending)
                }
            case .done:
                SheetTitle(title: "“\(host?.guest ?? "")” is added", text: "Press They Match there too, if you have not yet. It is in your list in a moment.")
                HStack { Spacer(); Button("Done") { done() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
            }
        }
        .onAppear { focused = true }
        .onDisappear { if step == .digits { stop() } }
    }

    /// Forgotten at once, so a yes to Touch ID that comes after this has nobody to give the key to.
    private func stop() {
        guard let host else { return }
        self.host = nil
        Task { await host.stop() }
    }

    private func look() {
        guard let code = SyncPairing.read(typed), step == .typing else { return }
        step = .looking
        trouble = nil
        Task {
            do {
                host = try await SyncPairing.Host(code: code, meeting: sync.http())
                step = .digits
            } catch {
                trouble = JoinSheet.words(error)
                step = .typing
                focused = true
            }
        }
    }

    private func give() {
        step = .sending
        Task {
            do {
                // Said no, or closed meanwhile: nothing goes over, and the digits are still there.
                guard let secret = await sync.secret(because: "give another Mac everything you sync"), let host else { step = .digits; return }
                try await host.give(secret, name: sync.deviceName)
                step = .done
            } catch {
                trouble = JoinSheet.words(error)
                typed = ""
                step = .typing
            }
        }
    }
}

/// Who gets a new key. Everyone on the list is named: whoever has the group's key, also a stolen Mac, can put a name on it.
private struct NewKeySheet: View {
    let without: SyncModel.Device?
    let go: (SyncSheet?) -> Void
    private let sync = SyncModel.shared
    /// What the list held when the sheet opened. Only what was on the screen counts as agreed to.
    @State private var others: [SyncModel.Device] = []
    @State private var out: Set<String> = []
    @State private var trouble: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SheetTitle(title: without.map { "Remove “\($0.name)”?" } ?? "Make a new key?",
                       text: without == nil
                           ? "Your Macs go on with a new key and new recovery words. The old words stop working."
                           : "It gets nothing new from now on, but keeps what it already has. If it was lost or stolen, change your important passwords too. You get new recovery words.")
            if !others.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("These Macs stay. Take the tick off any you do not know.").fixedSize(horizontal: false, vertical: true)
                    ForEach(others) { device in
                        Toggle(isOn: Binding { !out.contains(device.id) } set: { if $0 { out.remove(device.id) } else { out.insert(device.id) } }) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(device.name)
                                Text("Last used \(device.seen.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.leading, 4)
                        }
                        .toggleStyle(.checkbox).disabled(working)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            if let trouble { Text(trouble).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { go(nil) }.keyboardShortcut(.cancelAction).disabled(working)
                Button(without == nil ? "Make New Key" : "Remove", action: make).buttonStyle(.borderedProminent).disabled(working)
            }
        }
        .onAppear(perform: read)
    }

    private func read() { others = sync.devices.filter { !$0.isThis && $0.id != without?.id } }

    private func make() {
        working = true
        trouble = nil
        Task {
            let removed = others.filter { out.contains($0.id) } + (without.map { [$0] } ?? [])
            let done = await sync.newKey(without: removed, staying: others.filter { !out.contains($0.id) })
            working = false
            if let words = done.words { go(.words(words, .new)); return }
            trouble = done.trouble
            // The list may be another one now: it is read again, and agreed to again.
            if done.trouble != nil { read() }
        }
    }
}

/// The 24 words typed in, on a Mac with no other one at hand.
private struct TypeWordsSheet: View {
    let go: (SyncSheet?) -> Void
    private let sync = SyncModel.shared
    @State private var typed = ""
    @State private var trouble: String?
    @State private var working = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SheetTitle(title: "Type your 24 words", text: "In their order, with spaces between them. The first four letters of each are enough.")
            TextEditor(text: $typed)
                .font(.body).scrollContentBackground(.hidden).frame(height: 96).padding(8)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .autocorrectionDisabled().focused($focused)
            if let trouble { Text(trouble).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { go(nil) }.keyboardShortcut(.cancelAction).disabled(working)
                Button("Add This Mac", action: add).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(working || typed.isEmpty)
            }
        }
        .onAppear { focused = true }
    }

    private func add() {
        switch SyncSecret.read(words: typed) {
        case .failure(.count(let count)): trouble = "That is \(count) \(count == 1 ? "word" : "words"). There are 24."
        case .failure(.unknown(let word)): trouble = "“\(word)” is not one of the words. Check how it is spelled."
        case .failure(.check): trouble = "Every word exists, but one is wrong or two changed places."
        case .success(let secret):
            working = true
            trouble = nil
            Task {
                trouble = await sync.turnOn(secret, joining: true)
                working = false
                if trouble == nil { go(nil) }
            }
        }
    }
}

// MARK: - The other Macs' tabs

/// Shows what is open on the person's other Macs, in the sidebar's drawer. There only while there is something to show.
final class OtherMacsPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        var shown: String?
        func show() {
            if SyncModel.shared.others.isEmpty {
                if let id = shown { ctx.remove(id); shown = nil }
            } else if shown == nil {
                shown = ctx.add(.sidebarSection, "tabs", order: 50, .panel(.init(title: "Other Macs", symbol: "laptopcomputer", content: .native("other-macs"))))
            }
        }
        ctx.on("sync.changed") { _ in show() }
        show()
        ctx.add(.command, "now", order: 90, .command(.init(title: "Sync Now", symbol: "arrow.triangle.2.circlepath") {
            if SyncModel.shared.on { SyncModel.shared.syncNow(); AppModel.shared.toast("Syncing") } else { (NSApp.delegate as? AppDelegate)?.showSettings(pane: "sync") }
        }))
    }
}

struct OtherMacsSection: View {
    private let sync = SyncModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(sync.others) { mac in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text("On \(mac.name)").lineLimit(1)
                        Spacer(minLength: 4)
                        Text(mac.time.formatted(.relative(presentation: .named))).opacity(0.75).lineLimit(1)
                    }
                    .font(theme.font(-2, weight: .medium)).foregroundStyle(theme.ink.opacity(0.55))
                    .padding(.horizontal, 9).frame(height: 24)
                    ForEach(mac.desks) { desk in
                        ForEach(Array(desk.tabs.enumerated()), id: \.offset) { _, tab in OtherTabRow(tab: tab, desk: desk) }
                    }
                }
            }
        }
    }
}

private struct OtherTabRow: View {
    @Environment(\.browser) private var browser
    let tab: SyncModel.OtherTabs.Tab
    let desk: SyncModel.OtherTabs.Desk
    @Environment(\.theme) private var theme
    @State private var hovering = false

    private var url: URL? { URL(string: tab.url) }

    var body: some View {
        Button { if let url { browser.newTab(url: url) } } label: {
            HStack(spacing: 9) {
                Image(systemName: Symbol.filled(desk.symbol)).font(.system(size: 11, weight: .semibold)).frame(width: 18, height: 18).foregroundStyle(theme.ink.opacity(0.6))
                Text(tab.title.isEmpty ? (url?.host ?? tab.url) : tab.title).font(theme.font()).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background(theme.ink.opacity(hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(desk.name): \(tab.url)")
        .contextMenu {
            Button("Open in New Tab") { if let url { browser.newTab(url: url) } }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(tab.url, forType: .string)
            }
        }
    }
}
