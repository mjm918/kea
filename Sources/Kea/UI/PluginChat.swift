import KeaCore
import SwiftUI

/// A talk with an agent of the plugin's own:
/// `{ messages: [{ role: "user" | "assistant" | "note" | "error", text }], typing, busy, placeholder, starters, emptyTitle, onSend }`.
/// `typing` is the answer while it grows (what `kea.ai` hands to `onText`); `busy` shows that one is on its way.
/// The plugin keeps the messages; this only draws them and sends back what is typed.
struct PartChat: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @State private var draft = ""
    @FocusState private var focused: Bool

    private struct Line: Identifiable {
        let id: Int
        let role: String
        let text: String
    }

    private var lines: [Line] {
        node.array("messages").enumerated().compactMap { index, item in
            guard let text = item["text"]?.stringValue, !text.isEmpty else { return nil }
            return Line(id: index, role: item["role"]?.stringValue ?? "assistant", text: text)
        }
    }

    var body: some View {
        let lines = lines
        let busy = node.bool("busy") ?? false
        let typing = node.string("typing") ?? ""
        VStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if lines.isEmpty, typing.isEmpty, !busy { empty }
                        ForEach(lines) { line in row(line) }
                        if !typing.isEmpty {
                            answer(typing)
                        } else if busy {
                            HStack(spacing: 7) {
                                ProgressView().controlSize(.mini)
                                Text("Thinking").font(theme.font(-1)).foregroundStyle(theme.ink2)
                            }
                            .transition(.opacity)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 2).padding(.top, 2)
                    .animation(.easeOut(duration: 0.18), value: lines.count)
                    .animation(.easeOut(duration: 0.18), value: busy)
                }
                .scrollIndicators(.never)
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                // The newest words stay in view, also while an answer grows.
                .onChange(of: lines.count) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: typing) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: busy) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
            }
            box(busy: busy)
        }
        // On a wide page the talk keeps to a width that reads well, at the leading edge like the rest of the page.
        .frame(maxWidth: 760, minHeight: 220, maxHeight: .infinity)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Pieces

    @ViewBuilder private func row(_ line: Line) -> some View {
        switch line.role {
        case "user":
            Text(line.text)
                .font(theme.font()).foregroundStyle(theme.ink)
                .textSelection(.enabled)
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(theme.selected, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 36)
        case "note", "error":
            // What the agent did on the way (a tool it used), or what went wrong.
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: line.role == "error" ? "xmark" : "checkmark")
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(theme.ink2).frame(width: 12)
                Text(line.text).font(theme.font(-1)).foregroundStyle(theme.ink2).lineLimit(line.role == "error" ? 4 : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        default:
            answer(line.text)
        }
    }

    private func answer(_ text: String) -> some View {
        Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
            .font(theme.font()).foregroundStyle(theme.ink)
            .lineSpacing(3)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Before the first message: what this agent is for, and things to ask with one click.
    @ViewBuilder private var empty: some View {
        let ideas = node.array("starters").compactMap(\.stringValue).prefix(4)
        VStack(alignment: .leading, spacing: 4) {
            if let title = node.string("emptyTitle") {
                Text(title).font(theme.font()).foregroundStyle(theme.ink2).padding(.bottom, 4)
            }
            ForEach(Array(ideas), id: \.self) { idea in
                Button { send(idea) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold)).foregroundStyle(theme.ink2).frame(width: 12)
                        Text(idea).font(theme.font()).foregroundStyle(theme.ink).lineLimit(1)
                    }
                }
                .buttonStyle(RowButtonStyle())
            }
        }
    }

    private func box(busy: Bool) -> some View {
        let ready = !busy && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(alignment: .bottom, spacing: 6) {
            TextField(node.string("placeholder") ?? "Ask", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(theme.font()).foregroundStyle(theme.ink)
                .lineLimit(1...5)
                .focused($focused)
                .onSubmit { if ready { send(draft) } }
                .padding(.vertical, 5)
            Button { send(draft) } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(ready ? chrome.buttonInk : theme.ink2.opacity(0.6))
                    .frame(width: 24, height: 24)
                    .background(ready ? AnyShapeStyle(chrome.button) : AnyShapeStyle(theme.ink.opacity(0.08)), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!ready)
            .help("Send (Return)")
            .accessibilityLabel("Send")
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 7)
        .background(theme.ink.opacity(0.07), in: shape)
        .overlay { if focused { shape.strokeBorder(chrome.accent.opacity(0.85), lineWidth: 1.5) } }
    }

    private func send(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, node.bool("busy") != true else { return }
        draft = ""
        PluginCall.run(pluginID, node.string("onSend"), [.string(words)])
    }
}
