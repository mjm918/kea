import AppKit
import KeaCore
import SwiftUI

// Parts the Assistant draws in the chat: the same native parts plugins use (cards, tables, charts,
// forms, a board), sent as plain data with the `show_ui` tool. What you type into them stays in the
// chat; a press on a part with an action goes back to the Assistant as your next message.

@MainActor
enum ChatParts {
    /// The name parts in the chat call back under, in place of a plugin's id.
    static let owner = "kea.chat/"

    static func owner(of entry: Int) -> String { owner + String(entry) }

    /// Only the Assistant in Kea has this tool: outside agents have no chat to draw in.
    static let tool = ToolSpec(
        name: "show_ui",
        description: """
        Draw native, interactive parts in the chat instead of describing them in words. Use it when the user has to \
        choose or fill something in (choices, a short form), and when a table, a chart, a few numbers, a card or a \
        board shows it better than text. `view` is one part, usually a vstack: {"type":"vstack","children":[…]}.
        Layout: vstack, hstack {spacing, align}, grid {columns or minWidth}, card {title, subtitle, symbol}, \
        section {title}, disclosure {title}, divider, spacer.
        Showing: text {text, style: title|headline|body|caption|mono, color: secondary|accent|red|green|…, markdown}, \
        label {text, symbol}, tag {text, color}, stat {title, value, caption, symbol}, progress {value 0…1, title}, \
        chart {kind: bar|line|area|pie, title, data: [{label, value, series}]}, \
        table {columns: [{id, title, align}], rows: [{id, <column id>: value}]}, empty {symbol, title, subtitle}.
        Asking: button {title, symbol, style: main|plain|destructive}, row {title, subtitle, symbol, trailing}, \
        field {name, title, placeholder, value}, textarea {name, title, value}, toggle {name, title, value}, \
        checkbox {name, title, value}, picker {name, title, value, options: ["A","B"] or [{id, title}]}, \
        segmented {name, title, value, options}, slider {name, title, value, min, max, step}, stepper {name, title, value, min, max}, \
        date {name, title, value: "2026-12-24"}, \
        board {name, canAdd, columns: [{id, title, cards: [{id, title, text, labels: ["red"], tags, due}]}]} (cards drag between columns), \
        sortable {name} with children that each have an id (rows drag into a new order).
        `symbol` is an SF Symbols name. Give a button, row, card or table an "action" (a short word): when the user \
        presses it, their next message carries that action and what every named part holds. Give it a "url" instead to \
        open a web page. After showing parts that ask something, end your turn and wait for the press. Do not repeat in \
        text what the parts already show. One main button at most.
        """,
        inputSchema: ToolSpec.schema([
            "view": ["type": "object", "description": "The part to draw, with its children."],
        ], required: ["view"])
    ) { input, caller in
        guard case .assistant = caller else { return .error("Only the Assistant in Kea has a chat to draw in.") }
        do {
            let block = try ChatUI.block(from: input["view"])
            AppModel.shared.assistant.run.showUI(block)
            let asks = !block.values.isEmpty || holdsAction(block.view)
            return ToolOutput(asks ? "Shown in the chat. End your turn now: what the user presses comes back as their next message."
                                   : "Shown in the chat. Do not repeat it in words.")
        } catch {
            return .error(error.localizedDescription)
        }
    }

    private static func holdsAction(_ node: ViewNode) -> Bool {
        node.props["action"] != nil || node.children.contains(where: holdsAction)
    }
}

extension AssistantModel {
    /// A part in the chat was pressed or changed.
    func partEvent(entry: Int, handler: String, args: [JSONValue]) {
        guard var block = run.uiBlock(entry) else { return }
        switch ChatUI.handle(handler, args: args, block: &block) {
        case .none:
            return
        case .changed:
            run.setUIBlock(entry, block)
        case .open(let url):
            AppModel.shared.browser.newTab(url: url)
        case .action(let id, let title, let extra):
            // One answer for each set of parts: they take no more presses after it.
            block.answered = title
            run.setUIBlock(entry, block)
            let hidden = ChatUI.report(action: id, extra: extra, values: block.values)
            lastPartReport = hidden
            Task { [weak self] in
                // The Assistant may still be ending the turn it drew these in.
                for _ in 0..<600 {
                    guard let self, self.run.state.isActive else { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                self?.sendPress(title, hidden: hidden)
            }
        }
    }

    func sendPress(_ title: String, hidden: String) {
        let app = AppModel.shared
        guard !run.state.isActive, let client = AIHub.shared.assistantClient() else { return }
        // The talk goes along with the press. Mail text in it stays where its account keeps it.
        guard take(client) else {
            run.sendLocal(title) { _, update in update(Self.chatKeptHere) }
            return
        }
        run.send(title, hidden: hidden)
        MailAssist.markComing(MailAssist.inHistory, in: run)
        watchRun()
    }
}

/// One set of parts in the chat.
struct ChatPartsView: View {
    let entry: Int
    let block: ChatUIBlock
    @Environment(\.theme) private var theme

    var body: some View {
        let node = ChatUI.wired(block)
        // A card is its own box. Everything else sits in one soft box, so it reads as one thing.
        let bare = node.type == "card" || node.type == "stat"
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        NodeView(node: node, pluginID: ChatParts.owner(of: entry))
            .padding(bare ? 0 : 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { if !bare { shape.fill(theme.ink.opacity(0.055)) } }
            .foregroundStyle(theme.ink)
            .environment(\.partsCompact, true)
            .disabled(block.answered != nil)
    }
}
