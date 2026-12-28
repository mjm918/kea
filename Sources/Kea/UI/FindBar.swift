import KeaCore
import SwiftUI

/// Find words on the open page: which match you are at, how many there are, and the way to the next one.
struct FindBar: View {
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var find = browser.find
        let none = find.count == nil || (find.count == 0 && !find.elsewhere)
        HStack(spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(theme.ink2)
                TextField("Find on page", text: $find.text)
                    .textFieldStyle(.plain).font(theme.font())
                    .focused($focused)
                    .onKeyPress(keys: [.return], phases: [.down, .repeat]) { press in
                        step(press.modifiers.contains(.shift) ? -1 : 1)
                        return .handled
                    }
                if let count {
                    Text(count).font(theme.font(-1)).monospacedDigit().foregroundStyle(theme.ink2)
                        .lineLimit(1).fixedSize()
                        .accessibilityLabel(spoken)
                }
            }
            // One width for the words and the count together: the buttons stay where they are while you type.
            .frame(width: 262)
            .padding(.trailing, 6)
            Button { step(-1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Previous Match (⇧⌘G)").disabled(none)
            Button { step(1) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Next Match (⌘G)").disabled(none)
            Button { browser.findOpen = false } label: { Image(systemName: "xmark") }
                .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Close (Esc)")
        }
        .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 4)
        .panelSurface(radius: 12)
        .onAppear { focused = true }
        .onChange(of: find.text) { find.look() }
        .onChange(of: find.focusAsked) {
            focused = true
            // Its words are selected, so typing starts a new search.
            Task { (browser.window?.firstResponder as? NSTextView)?.selectAll(nil) }
        }
    }

    private func step(_ by: Int) { Task { await browser.find.step(by) } }

    /// "3/180". "Found" is for words only WebKit itself can see: it finds them but does not count them.
    private var count: String? {
        let find = browser.find
        guard let all = find.count else { return nil }
        if all == 0 { return find.elsewhere ? "Found" : "0/0" }
        return "\((find.current ?? 0) + 1)/\(all)\(find.more ? "+" : "")"
    }

    private var spoken: String {
        let find = browser.find
        guard let all = find.count, all > 0 else { return find.elsewhere ? "Found" : "No matches" }
        return "Match \((find.current ?? 0) + 1) of \(all)"
    }
}

/// Where the matches are on the whole page, drawn over the scroll bar's track.
struct FindMarks: View {
    @Environment(\.browser) private var browser

    var body: some View {
        let find = browser.find
        Canvas { context, size in
            func line(_ at: Double, _ height: CGFloat, _ colour: Color, _ edge: Color) {
                let y = min(max(at * size.height - height / 2, 0), size.height - height)
                let shape = Path(roundedRect: CGRect(x: 1, y: y, width: size.width - 2, height: height), cornerRadius: 1)
                context.fill(shape, with: .color(colour))
                // Yellow alone does not show on a white page.
                context.stroke(shape, with: .color(edge), lineWidth: 0.5)
            }
            for mark in find.marks { line(mark, 2, Color(.sRGB, red: 1, green: 0.86, blue: 0.1), Color(.sRGB, red: 0.62, green: 0.48, blue: 0, opacity: 0.55)) }
            if let here = find.currentMark { line(here, 5, Color(.sRGB, red: 0.95, green: 0.5, blue: 0.1), Color(.sRGB, red: 0.55, green: 0.25, blue: 0, opacity: 0.7)) }
        }
        .frame(width: 12)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
