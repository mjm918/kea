import AppKit
import KeaCore
import SwiftUI

struct AssistantPanel: View {
    @Environment(\.browser) private var browser
    let panelID: String
    private let app = AppModel.shared
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool
    @State private var dropping = false

    var body: some View {
        let model = app.assistant!
        let run = model.run
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("Assistant").font(theme.font(2, weight: .semibold, title: true)).foregroundStyle(theme.ink)
                Spacer()
                if app.routines.on, run.entries.contains(where: { if case .user = $0 { true } else { false } }) {
                    Button { app.routines.newFromChat() } label: { Image(systemName: "repeat") }
                        .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Save as a Routine, to run again in one click")
                        .accessibilityLabel("Save as Routine")
                }
                Button { model.newChat() } label: { Image(systemName: "square.and.pencil") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink)).help("New Chat").disabled(run.entries.isEmpty)
                Button { browser.hidePanel(panelID) } label: { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Close (⌘J)")
            }
            .padding(.leading, 16).padding(.trailing, 8)
            .frame(height: 44)

            if !app.canAsk {
                setup
            } else if run.entries.isEmpty {
                empty(model)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            // A quote is drawn inside the message it goes with, not as a row of its own.
                            let quotes = Self.quotes(run.entries)
                            let lastAnswer = run.entries.last { if case .assistant = $0 { true } else { false } }?.id
                            ForEach(run.entries.filter { if case .quote = $0 { false } else { true } }) { entry in
                                EntryView(entry: entry, quote: quotes[entry.id], isLast: entry.id == lastAnswer, busy: run.state.isActive)
                                    .id(entry.id)
                            }
                            if run.state == .running, !run.currentActivity.isEmpty {
                                HStack(spacing: 7) {
                                    ProgressView().controlSize(.small)
                                    Text(run.currentActivity).font(theme.font(-1)).foregroundStyle(theme.ink2)
                                }
                            }
                            if case .failed(let message) = run.state {
                                Label(message, systemImage: "exclamationmark.triangle")
                                    .font(theme.font(-1)).foregroundStyle(theme.ink2)
                            }
                            Color.clear.frame(height: 1).id("end")
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        // The bar by a highlight, over every message: it may hang over the one before or after.
                        .overlayPreferenceValue(ChatPickedPlace.self) { ChatBarLayer(place: $0) }
                    }
                    .onChange(of: run.entries) { _, _ in withAnimation(theme.spring) { proxy.scrollTo("end", anchor: .bottom) } }
                }
                // A mail named under an answer opens in Mail; any other link goes where links always go.
                .environment(\.openURL, OpenURLAction { url in MailAssist.open(url) ? .handled : .systemAction })
            }

            if app.canAsk { composer(model) }
        }
        // Files dropped anywhere on the panel join the message.
        .onDrop(of: [.fileURL, .image], isTargeted: $dropping) { providers in
            // With no Assistant set up yet, a dropped file opens in a tab like anywhere else.
            guard app.canAsk else { return FileDrop.take(providers, in: browser) }
            AssistantFiles.take(providers)
            focused = true
            return true
        }
        .overlay { if dropping, app.canAsk { FileDropMark() } }
        .animation(.easeOut(duration: 0.15), value: dropping)
        .onAppear { focused = true }
        .onChange(of: app.assistant.focusRequest) { focused = true }
        // Typing a message lets the highlight in the talk go.
        .onChange(of: focused) { if focused { ChatSelection.shared.clear() } }
    }

    /// The quote that goes with each user message, by the message's id.
    static func quotes(_ entries: [AgentRun.Entry]) -> [Int: AgentRun.Quote] {
        var out: [Int: AgentRun.Quote] = [:]
        var waiting: AgentRun.Quote?
        for entry in entries {
            switch entry {
            case .quote(_, let quote): waiting = quote
            case .user(let id, _):
                if let waiting { out[id] = waiting }
                waiting = nil
            default: break
            }
        }
        return out
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a Claude API key to use the Assistant")
                .font(theme.font(1, weight: .semibold)).foregroundStyle(theme.ink)
            Text("The key is kept in your Mac's Keychain. What you ask, and the pages the Assistant reads for you, are sent to Claude with that key. Usage is billed to your Claude Console account.")
                .font(theme.font(-1)).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            Button("Open Settings") { (NSApp.delegate as? AppDelegate)?.showSettings(pane: "models") }
                .buttonStyle(BarButtonStyle(main: true)).padding(.top, 4)
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func empty(_ model: AssistantModel) -> some View {
        // With Mail on screen the help on offer is about mail: the conversation, the mail being written, or the lists.
        let inMail = MailAssist.on
        let hint: String? = inMail ? MailAssist.promise
            : (app.assistantReady ? nil : (AIHub.shared.assistantOthers.isEmpty
                ? "Answers come from Apple's model, on this Mac. Add a Claude key or another provider in Settings › AI so the Assistant can also do jobs on pages."
                : "Answers come from Apple's model, on this Mac. Pick a model for “Assistant in pages” in Settings › AI so the Assistant can also do jobs on pages."))
        let ideas = inMail ? MailAssist.ideas : ["Sum up this page", "What are the key numbers here?", "Find the contact details on this site"]
        return VStack(alignment: .leading, spacing: 4) {
            Text(inMail ? MailAssist.headline : (app.assistantReady ? "Ask about this page, or hand over a task." : "Ask about this page."))
                .font(theme.font()).foregroundStyle(theme.ink2).padding(.bottom, hint == nil ? 8 : 2).padding(.horizontal, 8)
                .fixedSize(horizontal: false, vertical: true)
            if let hint {
                Text(hint)
                    .font(theme.font(-2)).foregroundStyle(theme.ink2.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8).padding(.bottom, 10)
            }
            ForEach(ideas, id: \.self) { idea in
                Button { model.send(idea) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.ink2).frame(width: 14)
                        Text(idea).font(theme.font()).foregroundStyle(theme.ink)
                    }
                }
                .buttonStyle(RowButtonStyle())
            }
        }
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func composer(_ model: AssistantModel) -> some View {
        @Bindable var model = model
        let run = model.run
        let canSend = (!model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.attachments.isEmpty || model.quote != nil) && !run.state.isActive
        return VStack(alignment: .leading, spacing: 6) {
            if let quote = model.quote {
                // What the next message points back at. It goes away with the ✕, or when the message is sent.
                HStack(alignment: .top, spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(quote.whole ? (quote.fromAssistant ? "Replying to the Assistant" : "Replying to your message") : "Asking about")
                            .font(theme.font(-2, weight: .medium)).foregroundStyle(theme.ink2)
                        Text(quote.text.replacingOccurrences(of: "\n", with: " "))
                            .font(theme.font(-1)).foregroundStyle(theme.ink).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    .quoteMark()
                    Spacer(minLength: 0)
                    Button { withAnimation(.easeOut(duration: 0.15)) { model.quote = nil } } label: { Image(systemName: "xmark") }
                        .buttonStyle(IconButtonStyle(tint: theme.ink2, size: 20, iconSize: 9))
                        .help("Remove").accessibilityLabel("Remove the quote")
                }
                .padding(.top, 2)
                .transition(.opacity)
            }
            if !model.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        let parts = model.attachments.filter { $0.name.isEmpty }
                        if let first = parts.first {
                            // One screenshot, however many parts it was cut into.
                            AttachmentThumb(attachment: first, parts: parts.count) {
                                withAnimation(.snappy) { model.attachments.removeAll { $0.name.isEmpty } }
                            }
                        }
                        ForEach(model.attachments.filter { !$0.name.isEmpty }) { file in
                            let remove = { withAnimation(.snappy) { model.attachments.removeAll { $0.id == file.id } } }
                            if file.isImage { AttachmentThumb(attachment: file, remove: remove).help(file.name) }
                            else { FileChip(attachment: file, remove: remove) }
                        }
                    }
                    .padding(.top, 6).padding(.trailing, 6)
                }
            }
            if MailAssist.on {
                // What the Assistant is looking at: the conversation, the mail being written, or the list.
                HStack(spacing: 5) {
                    Image(systemName: "envelope.fill").font(.system(size: 9, weight: .semibold))
                    Text(MailAssist.looksAt).lineLimit(1)
                }
                .font(theme.font(-2)).foregroundStyle(theme.ink2)
            } else if let tab = browser.tab, tab.url != nil {
                HStack(spacing: 5) {
                    Favicon(tab: tab)
                    Text(tab.title).lineLimit(1)
                }
                .font(theme.font(-2)).foregroundStyle(theme.ink2)
            }
            HStack(alignment: .bottom, spacing: 6) {
                TextField(model.quote.map { $0.whole ? "Write your reply" : "Ask about the highlighted text" }
                            ?? (MailAssist.on ? MailAssist.placeholder : (app.assistantReady ? "Ask or give a task" : "Ask about this page")),
                          text: $model.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(theme.font())
                    .lineLimit(1...6)
                    .focused($focused)
                    .onSubmit { if canSend { send(model) } }
                    .padding(.vertical, 5)
                if run.state.isActive {
                    Button { app.agents.stopAll() } label: { Image(systemName: "stop.circle.fill").font(.system(size: 22)) }
                        .buttonStyle(.plain).foregroundStyle(theme.ink).help("Stop (Esc twice)")
                } else {
                    Button { send(model) } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(canSend ? chrome.buttonInk : theme.ink2.opacity(0.6))
                            .frame(width: 24, height: 24)
                            .background(canSend ? AnyShapeStyle(chrome.button) : AnyShapeStyle(theme.ink.opacity(0.08)), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend).help("Send (Return)")
                    .accessibilityLabel("Send")
                }
            }
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 8)
        .background(theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.line))
        .padding(10)
    }

    private func send(_ model: AssistantModel) {
        let text = model.draft
        model.draft = ""
        ChatSelection.shared.clear()
        model.send(text)
    }
}

extension View {
    /// The line down the left side of quoted text.
    func quoteMark() -> some View { modifier(QuoteMark()) }
}

private struct QuoteMark: ViewModifier {
    @Environment(\.theme) private var theme
    func body(content: Content) -> some View {
        content
            .padding(.leading, 9)
            .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1.5, style: .continuous).fill(theme.ink2.opacity(0.55)).frame(width: 3) }
    }
}

/// What the buttons and menus of a message do.
@MainActor
enum ChatActs {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        AppModel.shared.toast("Copied")
    }

    /// Points the next message at the highlighted text.
    static func ask(_ picked: String, entry: Int, fromAssistant: Bool) {
        AppModel.shared.assistant.point(at: picked, entry: entry, fromAssistant: fromAssistant, whole: false)
        ChatSelection.shared.clear()
    }

    /// Points the next message at a whole message.
    static func reply(_ text: String, entry: Int, fromAssistant: Bool) {
        AppModel.shared.assistant.point(at: text, entry: entry, fromAssistant: fromAssistant, whole: true)
        ChatSelection.shared.clear()
    }
}

/// The words of one message: they can be highlighted, and a small bar shows by the highlight.
private struct MessageText: View {
    let entry: Int
    let text: String
    let fromAssistant: Bool
    private var picked: ChatSelection { .shared }

    var body: some View {
        let actions = ChatTextActions(ask: { ChatActs.ask($0, entry: entry, fromAssistant: fromAssistant) },
                                      reply: { ChatActs.reply(text, entry: entry, fromAssistant: fromAssistant) },
                                      copyAll: { ChatActs.copy(text) })
        let mine = picked.entry == entry
        ChatText(entry: entry, text: text, markdown: fromAssistant, lineSpacing: fromAssistant ? 3 : 0, actions: actions)
            // The message with the highlight says where it is, so the bar can be put by it from outside.
            .anchorPreference(key: ChatPickedPlace.self, value: .bounds) { mine ? $0 : nil }
    }
}

/// Where the message with the highlight sits in the talk.
private struct ChatPickedPlace: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// The bar by a highlight, drawn once over the whole talk. Drawn inside its own message it could not be pressed
/// where it hangs over the message before or after: a message takes presses in its own box only.
private struct ChatBarLayer: View {
    /// The highlighted message's box. Nil while that message is not on screen.
    let place: Anchor<CGRect>?
    private var picked: ChatSelection { .shared }

    var body: some View {
        let shows = picked.showsBar && place != nil
        GeometryReader { proxy in
            if shows, let place {
                // Over the first highlighted line, or under the last one when there is no room over it.
                let origin = proxy[place].origin
                let frame = picked.barFrame
                ChatSelectionBar(ask: { picked.ask() }, copy: { ChatActs.copy(picked.text) })
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { picked.barSize = $0 }
                    .frame(width: frame.width, height: frame.height, alignment: .topLeading)
                    .offset(x: origin.x + frame.minX, y: origin.y + frame.minY)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: shows)
    }
}

private struct EntryView: View {
    let entry: AgentRun.Entry
    /// What this message points back at, when it is the user's.
    var quote: AgentRun.Quote?
    /// The newest answer: its buttons always show.
    var isLast = false
    /// An answer is still being made.
    var busy = false
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        switch entry {
        case .quote:
            EmptyView()
        case .user(let id, let text):
            HStack(alignment: .bottom, spacing: 4) {
                Spacer(minLength: 0)
                Button { ChatActs.copy(text) } label: { Image(systemName: "doc.on.doc.fill") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink2, size: 24, iconSize: 11))
                    .help("Copy").accessibilityLabel("Copy your message")
                    .opacity(hovering ? 1 : 0).allowsHitTesting(hovering)
                VStack(alignment: .leading, spacing: 6) {
                    if let quote {
                        Text(quote.text.replacingOccurrences(of: "\n", with: " "))
                            .font(theme.font(-1)).foregroundStyle(theme.ink2)
                            .lineLimit(3).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            .quoteMark()
                            .help(quote.text)
                            .accessibilityLabel((quote.whole ? "In reply to: " : "About: ") + quote.text)
                    }
                    MessageText(entry: id, text: text, fromAssistant: false)
                }
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(theme.selected, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .padding(.leading, 8)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
        case .images(_, let attachments):
            let parts = attachments.filter { $0.name.isEmpty }
            VStack(alignment: .trailing, spacing: 6) {
                if let first = parts.first, let image = NSImage(data: first.data) {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                        .frame(maxWidth: 200, maxHeight: 160)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.line))
                        .overlay(alignment: .bottomTrailing) {
                            if parts.count > 1 { PartsBadge(count: parts.count).padding(5) }
                        }
                }
                ForEach(attachments.filter { !$0.name.isEmpty }) { file in
                    if file.isImage, let image = NSImage(data: file.data) {
                        Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                            .frame(maxWidth: 160, maxHeight: 120)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.line))
                            .help(file.name)
                    } else {
                        FileChip(attachment: file)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant(let id, let text):
            // Its buttons show for the newest answer, and for an older one under the pointer. Their room is always
            // kept, so nothing moves when they come and go.
            let shows = (hovering || isLast) && !(busy && isLast)
            VStack(alignment: .leading, spacing: 2) {
                MessageText(entry: id, text: text, fromAssistant: true)
                HStack(spacing: 0) {
                    Button { ChatActs.copy(text) } label: { Image(systemName: "doc.on.doc.fill") }
                        .help("Copy").accessibilityLabel("Copy this answer")
                    Button { ChatActs.reply(text, entry: id, fromAssistant: true) } label: { Image(systemName: "arrowshape.turn.up.left.fill") }
                        .help("Reply").accessibilityLabel("Reply to this answer")
                }
                .buttonStyle(IconButtonStyle(tint: theme.ink2, size: 24, iconSize: 11))
                .padding(.leading, -6)
                .opacity(shows ? 1 : 0).allowsHitTesting(shows)
                .animation(.easeOut(duration: 0.12), value: shows)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
        case .picks(_, let title, let items):
            PickList(title: title, items: items)
        case .ui(let id, let block):
            ChatPartsView(entry: id, block: block)
        case .steps(_, let steps):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(steps) { step in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Group {
                            switch step.status {
                            case .running: ProgressView().controlSize(.mini)
                            case .done: Image(systemName: "checkmark")
                            case .failed: Image(systemName: "xmark")
                            }
                        }
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(theme.ink2).frame(width: 12)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(step.title).font(theme.font(-1)).foregroundStyle(theme.ink2).lineLimit(1)
                            if let note = step.note, step.status == .failed {
                                Text(note).font(theme.font(-2)).foregroundStyle(theme.ink2.opacity(0.8)).lineLimit(2)
                            }
                        }
                    }
                }
            }
        case .notice(_, let text):
            Text(text).font(theme.font(-1)).foregroundStyle(theme.ink2)
        }
    }

}

/// Things an answer is about, as rows in one box: who, what the answer says, a quieter line, a time. A click opens one.
private struct PickList: View {
    let title: String
    let items: [AgentRun.Pick]
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            if !title.isEmpty {
                Text(title).font(theme.font(-2, weight: .medium)).foregroundStyle(theme.ink2).padding(.leading, 2)
            }
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Rectangle().fill(theme.line).frame(height: 1).padding(.leading, 12) }
                    PickRow(item: item) { if let url = URL(string: item.url) { openURL(url) } }
                }
            }
            .background(theme.raised, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(theme.line))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PickRow: View {
    let item: AgentRun.Pick
    let open: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.title).font(theme.font(weight: .semibold)).foregroundStyle(theme.ink).lineLimit(1)
                    Spacer(minLength: 0)
                    if !item.side.isEmpty {
                        Text(item.side).font(theme.font(-2)).foregroundStyle(theme.ink2).lineLimit(1).layoutPriority(1)
                    }
                }
                if !item.note.isEmpty {
                    Text(item.note).font(theme.font()).foregroundStyle(theme.ink).lineSpacing(2)
                        .lineLimit(4).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                if !item.detail.isEmpty {
                    Text(item.detail).font(theme.font(-1)).foregroundStyle(theme.ink2).lineLimit(1)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? theme.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel([item.title, item.note, item.detail].filter { !$0.isEmpty }.joined(separator: ". "))
        .accessibilityHint("Opens it")
    }
}

/// A picture waiting to be sent, with a button to take it off.
private struct AttachmentThumb: View {
    let attachment: AgentRun.Attachment
    var parts = 1
    let remove: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Group {
            if let image = NSImage(data: attachment.data) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
            } else {
                Image(systemName: "photo.fill").foregroundStyle(theme.ink2)
            }
        }
        .frame(width: 54, height: 40)
        .clipShape(shape)
        .overlay(shape.strokeBorder(theme.line))
        .overlay(alignment: .bottomTrailing) { if parts > 1 { PartsBadge(count: parts).padding(3) } }
        .overlay(alignment: .topTrailing) {
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 14))
                    .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
            }
            .buttonStyle(.plain)
            .offset(x: 5, y: -5)
            .opacity(hovering ? 1 : 0.85)
            .help("Remove")
            .accessibilityLabel("Remove picture")
        }
        .onHover { hovering = $0 }
    }
}

/// "7 parts": a tall page sent as several pieces of one picture.
private struct PartsBadge: View {
    let count: Int
    var body: some View {
        Text("\(count) parts")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .help("A tall page is sent in \(count) parts, so it stays sharp")
    }
}
