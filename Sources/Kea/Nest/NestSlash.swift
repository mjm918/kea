import AppKit
import KeaCore
import SwiftUI

/// The menu that opens when you type "/": what can go on the page.
struct NestSlash: Equatable {
    /// Where the "/" is, in the room's window coordinates.
    var frame: CGRect
    var query = ""
    var index = 0
}

struct NestCommand: Identifiable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    /// Other words people type for it.
    var words: [String] = []
    let run: @MainActor (NestSession) -> Void
}

enum NestSlashKey { case up, down, enter, escape }

extension NestSession {
    static var commands: [NestCommand] {
        [
            NestCommand(id: "section", title: "Heading", detail: "Or type ## and a space", symbol: "textformat.size.larger", words: ["title", "h2", "section"]) { $0.text.setKind(.section) },
            NestCommand(id: "heading", title: "Big Heading", detail: "Or type # and a space", symbol: "textformat.size", words: ["title", "h1", "large"]) { $0.text.setKind(.heading) },
            NestCommand(id: "small", title: "Small Heading", detail: "Or type ### and a space", symbol: "textformat.size.smaller", words: ["h3", "sub"]) { $0.text.setKind(.small) },
            NestCommand(id: "todo", title: "To-Do", detail: "A line with a box to tick", symbol: "checkmark.square", words: ["task", "check", "box", "list"]) { $0.text.setKind(.todo) },
            NestCommand(id: "bullet", title: "List", detail: "Lines with a dot", symbol: "list.bullet", words: ["bullet", "points", "ul"]) { $0.text.setKind(.bullet) },
            NestCommand(id: "number", title: "Numbered List", detail: "Lines that count", symbol: "list.number", words: ["ol", "steps", "1"]) { $0.text.setKind(.number) },
            NestCommand(id: "quote", title: "Quote", detail: "Somebody else's words", symbol: "text.quote", words: ["cite"]) { $0.text.setKind(.quote) },
            NestCommand(id: "code", title: "Code", detail: "Letters of one width, kept as typed", symbol: "chevron.left.forwardslash.chevron.right", words: ["mono", "snippet"]) { $0.text.setKind(.code) },
            NestCommand(id: "line", title: "Divider", detail: "A line across the page", symbol: "minus", words: ["rule", "hr", "separator"]) { $0.text.put([NestBlock(.line)], name: "Divider") },
        ]
    }

    /// What fits the letters typed after "/": names that begin with them first, then the rest.
    func commands(for query: String) -> [NestCommand] {
        let all = Self.commands
        let q = query.lowercased()
        guard !q.isEmpty else { return all }
        let first = all.filter { $0.title.lowercased().split(separator: " ").contains { $0.hasPrefix(q) } }
        let second = all.filter { one in !first.contains { $0.id == one.id } && one.words.contains { $0.hasPrefix(q) } }
        return first + second
    }

    /// "/" was typed. The menu opens at the start of a line or after a space, so "and/or" stays words.
    func slashTyped() {
        guard let before = beforeCaret(), before.hasSuffix("/") else { return }
        let lead = before.dropLast()
        guard lead.isEmpty || lead.last == " ", text.line?.mark.kind != .code, text.line?.mark.kind != .title, let frame = room?.frameOfSelection() else { return }
        textBar = nil
        slash = NestSlash(frame: frame)
    }

    private func beforeCaret() -> String? {
        guard let line = text.line, let string = text.textStorage?.string, text.selectedRange().length == 0 else { return nil }
        return (string as NSString).substring(with: NSRange(location: line.range.location, length: text.selectedRange().location - line.range.location))
    }

    /// The letters after "/" changed, or the cursor went away.
    func slashMoved() {
        guard var now = slash else { return }
        guard let before = beforeCaret(), let at = before.lastIndex(of: "/") else { slash = nil; return }
        let query = String(before[before.index(after: at)...])
        // A space after nothing, or words nothing fits: the person is just writing.
        guard query.count <= 20, !query.hasPrefix(" "), !commands(for: query).isEmpty else { slash = nil; return }
        guard query != now.query else { return }
        now.query = query
        now.index = 0
        slash = now
    }

    /// The menu's keys. True when it used one.
    func slashKey(_ key: NestSlashKey) -> Bool {
        guard var now = slash else { return false }
        let list = commands(for: now.query)
        switch key {
        case .up: now.index = now.index > 0 ? now.index - 1 : list.count - 1
        case .down: now.index = now.index < list.count - 1 ? now.index + 1 : 0
        case .escape: slash = nil; return true
        case .enter:
            guard list.indices.contains(now.index) else { slash = nil; return false }
            take(list[now.index])
            return true
        }
        slash = now
        return true
    }

    func take(_ command: NestCommand) {
        guard let now = slash else { return }
        slash = nil
        text.dropBack(now.query.utf16.count + 1)
        command.run(self)
        if room?.window?.firstResponder === room?.window { room?.window?.makeFirstResponder(text) }
    }
}

struct NestSlashMenu: View {
    let session: NestSession
    let slash: NestSlash
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    static let row: CGFloat = 44

    var body: some View {
        let list = session.commands(for: slash.query)
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, command in
                        NestSlashRow(command: command, picked: i == slash.index) { session.take(command) }
                            .id(command.id)
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.never)
            .frame(width: 296, height: min(CGFloat(list.count), 6) * Self.row + 12)
            .onChange(of: slash.index) { _, index in
                if list.indices.contains(index) { reader.scrollTo(list[index].id) }
            }
        }
        .panelSurface(radius: 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Add to the page")
    }
}

private struct NestSlashRow: View {
    let command: NestCommand
    let picked: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let ink = picked ? chrome.buttonInk : theme.ink
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: Symbol.filled(command.symbol)).font(.system(size: 13, weight: .semibold)).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(command.title).font(.system(size: 13, weight: .semibold))
                    Text(command.detail).font(.system(size: 11.5)).opacity(picked ? 0.92 : 0.7)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 10)
            .frame(height: NestSlashMenu.row)
            .background(picked ? AnyShapeStyle(chrome.button) : AnyShapeStyle(theme.ink.opacity(hovering ? 0.07 : 0)), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}
