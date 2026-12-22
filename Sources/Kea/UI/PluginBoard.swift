import AppKit
import KeaCore
import SwiftUI

// A board of columns and cards a plugin described, with real drag and drop: take a card, the others
// make room where it would land, let go and it settles there. Columns move the same way by their
// title. The plugin is told what moved and draws the board again; until it does, the board holds the
// order the drag left, so nothing jumps back for a moment.

/// Where the parts of a board sit, in the board's own space. Written as the board lays out and read by
/// the drag. Not observed: a frame changing must not redraw the board.
final class BoardFrames {
    var cards: [String: CGRect] = [:]
    var columns: [String: CGRect] = [:]
    var heads: [String: CGRect] = [:]
    /// The stack of cards in each column: where its first card starts, wherever it is scrolled to.
    var stacks: [String: CGRect] = [:]
    /// The part of each column that shows its cards.
    var windows: [String: CGRect] = [:]
    /// The row of columns: where the first one starts.
    var row: CGRect = .zero
    var gap: CGRect = .zero
}

@MainActor @Observable
final class BoardEngine {
    enum Kind { case card, column }

    struct Drag: Equatable {
        var kind: Kind
        var id: String
        var size: CGSize
        /// Where the pointer took hold, from the thing's top left corner.
        var grab: CGSize
        var point: CGPoint
        /// For a card: the column it is over. For a column: itself.
        var column: String
        /// Its place there, counted without itself.
        var index: Int
        /// Set when it is let go: the corner of the gap it flies into.
        var landing: CGPoint?

        var corner: CGPoint { landing ?? CGPoint(x: point.x - grab.width, y: point.y - grab.height) }
    }

    /// The order a finished drag left, until the plugin says how things are now.
    struct Held: Equatable {
        var columns: [String]
        var cards: [String: [String]]
    }

    enum Entry: Identifiable {
        case card(BoardCard)
        case gap
        var id: String { if case .card(let card) = self { "card:" + card.id } else { "gap" } }
    }

    enum ColumnEntry: Identifiable {
        case column(BoardColumn)
        case gap
        var id: String { if case .column(let column) = self { "column:" + column.id } else { "gap" } }
    }

    var drag: Drag?
    var held: Held?
    @ObservationIgnored let frames = BoardFrames()
    /// What is on show, without the drag. Set each time the board draws.
    @ObservationIgnored var data = BoardData()
    @ObservationIgnored var movesCards = true
    @ObservationIgnored var movesColumns = false
    /// This press did not begin on anything that drags: it is left alone until the button comes up.
    @ObservationIgnored var ignoring = false
    @ObservationIgnored var cardSpacing = 8.0
    @ObservationIgnored var columnSpacing = 12.0
    @ObservationIgnored private var catchUp: Task<Void, Never>?
    @ObservationIgnored private var cursorPushed = false

    static let move = Animation.spring(response: 0.3, dampingFraction: 0.82)

    // MARK: What to draw

    func shown(_ base: BoardData) -> BoardData {
        held.map { base.arranged(columns: $0.columns, cards: $0.cards) } ?? base
    }

    func entries(for column: BoardColumn) -> [Entry] {
        guard let drag, drag.kind == .card else { return column.cards.map(Entry.card) }
        var out = column.cards.filter { $0.id != drag.id }.map(Entry.card)
        if drag.column == column.id { out.insert(.gap, at: min(drag.index, out.count)) }
        return out
    }

    func columnEntries(_ data: BoardData) -> [ColumnEntry] {
        guard let drag, drag.kind == .column else { return data.columns.map(ColumnEntry.column) }
        var out = data.columns.filter { $0.id != drag.id }.map(ColumnEntry.column)
        out.insert(.gap, at: min(drag.index, out.count))
        return out
    }

    // MARK: The drag

    /// The press moved far enough to be a drag. True when it began on a card, or on a column's title.
    func begin(at start: CGPoint) -> Bool {
        guard drag == nil, let column = data.columns.first(where: { frames.columns[$0.id]?.contains(start) == true }) else { return false }
        if movesCards, frames.windows[column.id]?.contains(start) ?? true,
           let index = column.cards.firstIndex(where: { frames.cards[$0.id]?.contains(start) == true }),
           let frame = frames.cards[column.cards[index].id] {
            drag = Drag(kind: .card, id: column.cards[index].id, size: frame.size,
                        grab: CGSize(width: start.x - frame.minX, height: start.y - frame.minY), point: start, column: column.id, index: index)
        } else if movesColumns, frames.heads[column.id]?.contains(start) == true, let frame = frames.columns[column.id],
                  let index = data.columns.firstIndex(where: { $0.id == column.id }) {
            drag = Drag(kind: .column, id: column.id, size: frame.size,
                        grab: CGSize(width: start.x - frame.minX, height: start.y - frame.minY), point: start, column: column.id, index: index)
        } else {
            return false
        }
        if !cursorPushed { cursorPushed = true; NSCursor.closedHand.push() }
        return true
    }

    func move(to point: CGPoint) {
        guard var next = drag, next.landing == nil else { return }
        next.point = point
        // It follows the pointer at once. Only the others, making room, move with a spring.
        drag = next
        let middle = CGPoint(x: next.corner.x + next.size.width / 2, y: next.corner.y + next.size.height / 2)
        var column = next.column, index = next.index
        switch next.kind {
        case .card:
            column = self.column(under: middle.x) ?? next.column
            let others = data.columns.first { $0.id == column }?.cards.filter { $0.id != next.id } ?? []
            index = BoardLayout.slot(lengths: others.map { Double(frames.cards[$0.id]?.height ?? 44) }, spacing: cardSpacing,
                                     start: Double(frames.stacks[column]?.minY ?? 0), center: Double(middle.y))
        case .column:
            let others = data.columns.filter { $0.id != next.id }
            index = BoardLayout.slot(lengths: others.map { Double(frames.columns[$0.id]?.width ?? 280) }, spacing: columnSpacing,
                                     start: Double(frames.row.minX), center: Double(middle.x))
        }
        guard column != next.column || index != next.index else { return }
        withAnimation(Self.move) {
            drag?.column = column
            drag?.index = index
        }
    }

    /// The column whose width holds this x, or else the nearest one.
    private func column(under x: CGFloat) -> String? {
        let known = data.columns.compactMap { column in frames.columns[column.id].map { (column.id, $0) } }
        if let inside = known.first(where: { $0.1.minX <= x && x < $0.1.maxX }) { return inside.0 }
        return known.min { abs($0.1.midX - x) < abs($1.1.midX - x) }?.0
    }

    /// Let go. It flies into the gap, then the plugin is told what moved.
    func drop(card: @escaping (BoardMove) -> Void, column: @escaping (String, Int) -> Void) {
        ignoring = false
        guard let dropped = drag, dropped.landing == nil else { return }
        if cursorPushed { cursorPushed = false; NSCursor.pop() }
        let landing = frames.gap == .zero ? dropped.corner : frames.gap.origin
        let settle = { [weak self] in
            guard let self, let now = self.drag, now.id == dropped.id, now.landing != nil else { return }
            self.settle(now, card: card, column: column)
        }
        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) { drag?.landing = landing } completion: { settle() }
        // If the animation never reports back, the board must not stay frozen with a card in the air.
        Task { [settle] in
            try? await Task.sleep(for: .milliseconds(600))
            settle()
        }
    }

    private func settle(_ dropped: Drag, card: (BoardMove) -> Void, column: (String, Int) -> Void) {
        var next = data
        var still = Transaction()
        still.disablesAnimations = true
        switch dropped.kind {
        case .card:
            let move = next.move(card: dropped.id, to: dropped.column, index: dropped.index)
            withTransaction(still) {
                if move != nil { hold(next) }
                drag = nil
            }
            if let move { card(move) }
        case .column:
            let moved = next.move(column: dropped.id, to: dropped.index)
            withTransaction(still) {
                if moved { hold(next) }
                drag = nil
            }
            if moved { column(dropped.id, dropped.index) }
        }
        frames.gap = .zero
    }

    /// The press ended some other way (the window lost it): everything goes back.
    func cancel() {
        ignoring = false
        if cursorPushed { cursorPushed = false; NSCursor.pop() }
        guard drag != nil, drag?.landing == nil else { return }
        withAnimation(Self.move) { drag = nil }
        frames.gap = .zero
    }

    private func hold(_ next: BoardData) {
        held = Held(columns: next.columns.map(\.id), cards: Dictionary(next.columns.map { ($0.id, $0.cards.map(\.id)) }, uniquingKeysWith: { a, _ in a }))
        catchUp?.cancel()
        // A plugin that does not take the move shows its own order again soon.
        catchUp = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, let self else { return }
            withAnimation(Self.move) { self.held = nil }
        }
    }

    /// The plugin drew the board again: its order is the truth.
    func caughtUp() {
        catchUp?.cancel()
        if held != nil { held = nil }
    }
}

/// Tells the drag where a part of the board sits.
private struct BoardSpot: ViewModifier {
    let on: Bool
    let write: (CGRect) -> Void

    func body(content: Content) -> some View {
        if on {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BoardView.space)) } action: { write($0) }
        } else {
            content
        }
    }
}

/// A floating glass pane, the way Kea draws a column: no hard line around it, a little light along the top.
private struct BoardPane: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        if theme.usesGlass {
            content
                .clipShape(shape)
                .glassBehind(.regular.tint(theme.ink.opacity(0.04)), in: shape)
                .overlay {
                    shape.strokeBorder(LinearGradient(colors: [theme.ink.opacity(0.16), theme.ink.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
        } else {
            content
                .background(theme.raised, in: shape)
                .clipShape(shape)
        }
    }
}

/// Where a dragged card or column would land.
private struct BoardGap: View {
    let size: CGSize
    var radius: CGFloat = 10
    @Environment(\.theme) private var theme

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(theme.ink.opacity(0.06))
            .frame(width: size.width, height: size.height)
    }
}

/// Small things in a row that wrap to the next line when the row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

// MARK: - A card

struct BoardCardFace: View {
    let card: BoardCard
    let pluginID: String
    /// In the air, held by the pointer: it needs a ground of its own, as it passes over other cards.
    var floating = false
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Group {
            if let face = card.view.flatMap(ViewNode.init(json:)) {
                NodeView(node: face, pluginID: pluginID)
            } else {
                usual
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if floating {
                shape.fill(.regularMaterial)
                shape.fill(theme.ink.opacity(0.08))
            } else {
                shape.fill(theme.ink.opacity(hovering ? 0.115 : 0.07))
            }
        }
        .contentShape(shape)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    /// "2026-12-24" reads as "24 Dec" (with the year when it is not this one). Other words are shown as they are.
    static func day(_ text: String) -> String {
        guard text.count == 10, let date = PartDate.read(text) else { return text }
        let sameYear = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: Date())
        return date.formatted(sameYear ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
    }

    private var usual: some View {
        VStack(alignment: .leading, spacing: 6) {
            let colours = card.labels.compactMap(PartColor.named)
            if !colours.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(colours.prefix(8).enumerated()), id: \.offset) { _, colour in
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(colour).frame(width: 30, height: 5)
                    }
                }
                .padding(.bottom, 1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let symbol = card.symbol { Image(systemName: symbol).font(.system(size: theme.size - 1)).foregroundStyle(theme.ink2) }
                Text(card.title).font(theme.font()).foregroundStyle(theme.ink).lineLimit(5).fixedSize(horizontal: false, vertical: true)
            }
            if let text = card.text {
                Text(text).font(theme.font(-2)).foregroundStyle(theme.ink2).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            if let progress = card.progress {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.ink.opacity(0.1))
                        Capsule().fill(theme.ink.opacity(0.55)).frame(width: max(3, geo.size.width * progress))
                    }
                }
                .frame(height: 3)
                .padding(.top, 1)
            }
            if card.due != nil || !card.tags.isEmpty {
                FlowLayout(spacing: 4) {
                    if let due = card.due {
                        HStack(spacing: 3) {
                            Image(systemName: "calendar").font(.system(size: 9, weight: .medium))
                            Text(Self.day(due)).font(theme.font(-3, weight: .medium)).lineLimit(1)
                        }
                        .foregroundStyle(theme.ink2)
                        .frame(height: 18)
                        .padding(.trailing, 3)
                    }
                    ForEach(Array(card.tags.prefix(6).enumerated()), id: \.offset) { _, tag in PartTag(text: tag) }
                }
                .padding(.top, 1)
            }
        }
    }
}

/// The dragged thing in the air. It lifts as it is taken and settles as it lands.
private struct BoardLift<Content: View>: View {
    let drag: BoardEngine.Drag
    @ViewBuilder var content: Content
    @State private var lifted = false

    var body: some View {
        let up = lifted && drag.landing == nil
        content
            .frame(width: drag.size.width, height: drag.kind == .column ? drag.size.height : nil, alignment: .top)
            .rotationEffect(.degrees(up ? (drag.kind == .card ? 2.5 : 1.2) : 0))
            .scaleEffect(up ? 1.03 : 1)
            .shadow(color: .black.opacity(up ? 0.3 : 0), radius: up ? 18 : 0, y: up ? 10 : 0)
            .offset(x: drag.corner.x, y: drag.corner.y)
            .allowsHitTesting(false)
            .onAppear { withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { lifted = true } }
    }
}

// MARK: - A column

private struct BoardColumnView: View {
    let column: BoardColumn
    let all: [BoardColumn]
    let engine: BoardEngine
    let node: ViewNode
    let pluginID: String
    let width: CGFloat
    /// The tallest the column may be: the board's own height.
    let room: CGFloat
    @Binding var adding: String?
    /// The copy in the air while the column is dragged: it reports no places and takes no clicks.
    var floating = false
    @Environment(\.theme) private var theme
    @State private var stackHeight: CGFloat = 0
    @State private var draft = ""
    @FocusState private var typing: Bool

    private var canAdd: Bool { node.string("onAdd") != nil }

    var body: some View {
        let entries = floating ? column.cards.map(BoardEngine.Entry.card) : engine.entries(for: column)
        let foot: CGFloat = canAdd ? 40 : 8
        VStack(alignment: .leading, spacing: 0) {
            head
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: CGFloat(engine.cardSpacing)) {
                        ForEach(entries) { entry in
                            switch entry {
                            case .card(let card): cell(card)
                            case .gap:
                                BoardGap(size: CGSize(width: width - 16, height: engine.drag?.size.height ?? 44))
                                    .modifier(BoardSpot(on: true) { engine.frames.gap = $0 })
                            }
                        }
                        Color.clear.frame(height: 0).id("end")
                    }
                    .padding(.horizontal, 8)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stackHeight = $0 }
                    .modifier(BoardSpot(on: !floating) { engine.frames.stacks[column.id] = $0 })
                }
                .frame(height: min(max(stackHeight, 6), max(60, room - 38 - foot)))
                .modifier(BoardSpot(on: !floating) { engine.frames.windows[column.id] = $0 })
                .onChange(of: column.cards.count) { old, new in
                    // A card added from the box below comes into view.
                    if new > old, adding == column.id { withAnimation(BoardEngine.move) { proxy.scrollTo("end", anchor: .bottom) } }
                }
            }
            if canAdd { addRow.padding(.horizontal, 8).padding(.vertical, 6) } else { Color.clear.frame(height: 8) }
        }
        .frame(width: width)
        .modifier(BoardPane())
        .modifier(BoardSpot(on: !floating) { engine.frames.columns[column.id] = $0 })
        .animation(BoardEngine.move, value: stackHeight)
    }

    /// How many cards the list holds as drawn: a card in the air counts in the list it hangs over,
    /// so a limit turns red before the card is let go.
    private var count: Int {
        guard !floating, let drag = engine.drag, drag.kind == .card else { return column.cards.count }
        return column.cards.filter { $0.id != drag.id }.count + (drag.column == column.id ? 1 : 0)
    }

    private var head: some View {
        let count = count
        let over = column.limit.map { count > $0 } ?? false
        return HStack(spacing: 6) {
            if let symbol = column.symbol { Image(systemName: Symbol.filled(symbol)).font(.system(size: 11)).foregroundStyle(theme.ink2) }
            Text(column.title).font(theme.font(weight: .semibold)).foregroundStyle(theme.ink).lineLimit(1)
            Text(column.limit.map { "\(count)/\($0)" } ?? "\(count)")
                .font(theme.font(-2, weight: .medium)).monospacedDigit()
                .foregroundStyle(over ? Color(nsColor: .systemRed) : theme.ink2)
                .contentTransition(.numericText(value: Double(count)))
                .animation(.snappy(duration: 0.2), value: count)
            Spacer(minLength: 4)
            let items = PartMenuItem.list(column.menu)
            if !items.isEmpty {
                Menu { PartMenuItems(items: items, pluginID: pluginID) } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.ink2)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
        }
        .padding(.leading, 13).padding(.trailing, 8)
        .frame(height: 38)
        .contentShape(Rectangle())
        .modifier(BoardSpot(on: !floating) { engine.frames.heads[column.id] = $0 })
    }

    private func cell(_ card: BoardCard) -> some View {
        BoardCardFace(card: card, pluginID: pluginID)
            .modifier(BoardSpot(on: !floating) { engine.frames.cards[card.id] = $0 })
            .onTapGesture { PluginCall.run(pluginID, node.string("onCardTap"), [.string(card.id), .string(column.id)]) }
            .contextMenu {
                let items = PartMenuItem.list(card.menu)
                if !items.isEmpty { PartMenuItems(items: items, pluginID: pluginID) }
                // Moving without a drag, for anyone who would rather not drag.
                if node.string("onMove") != nil, all.count > 1 {
                    if !items.isEmpty { Divider() }
                    Menu("Move to") {
                        ForEach(all.filter { $0.id != column.id }) { other in
                            Button(other.title.isEmpty ? other.id : other.title) {
                                var next = engine.data
                                if let move = next.move(card: card.id, to: other.id, index: other.cards.count) {
                                    withAnimation(BoardEngine.move) { PluginCall.run(pluginID, node.string("onMove"), [move.json]) }
                                }
                            }
                        }
                    }
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }

    @ViewBuilder private var addRow: some View {
        if adding == column.id, !floating {
            TextField(node.string("addPlaceholder") ?? "Card title", text: $draft)
                .textFieldStyle(.plain)
                .font(theme.font())
                .foregroundStyle(theme.ink)
                .focused($typing)
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(theme.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1.5) }
                .onSubmit {
                    let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty else { adding = nil; return }
                    // The box stays open for the next card, as on Trello.
                    draft = ""
                    withAnimation(BoardEngine.move) { PluginCall.run(pluginID, node.string("onAdd"), [.string(column.id), .string(title)]) }
                    typing = true
                }
                .onExitCommand { adding = nil; draft = "" }
                .onAppear { typing = true }
                .onChange(of: typing) { _, on in if !on, draft.isEmpty, adding == column.id { adding = nil } }
        } else {
            Button { draft = ""; adding = column.id } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                    Text(node.string("addTitle") ?? "Add a card").font(theme.font(-1))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(theme.ink2)
            }
            .buttonStyle(RowButtonStyle())
        }
    }
}

// MARK: - The board

/// `{ columns: [{ id, title, symbol, limit, menu, cards: [{ id, title, text, labels, tags, due, progress, symbol, menu, view }] }],
///    onMove({ card, from, to, index }), onColumnMove(id, index), onCardTap(card, column), onAdd(column, title),
///    onAddColumn(), columnWidth }`
struct BoardView: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme
    @State private var engine = BoardEngine()
    @State private var adding: String?
    @GestureState private var pressing = false
    @Environment(\.partsCompact) private var compact
    @State private var boardWidth: CGFloat = 0
    @State private var rowHeight: CGFloat = 0

    static let space = "kea-board"
    /// The tallest a board gets in the chat. On a page it takes the height the page has.
    static let compactRoom: CGFloat = 380

    var body: some View {
        let base = BoardData(json: node.props["columns"])
        let data = engine.shown(base)
        let asked = CGFloat(min(max(node.number("columnWidth") ?? 272, 200), 480))
        // In the chat the lists share the width there is, down to a size a card still reads at.
        let lists = CGFloat(max(data.columns.count, 1))
        let shared = ((boardWidth - CGFloat(engine.columnSpacing) * (lists - 1)) / lists).rounded(.down)
        let width = compact && boardWidth > 0 ? min(asked, max(130, shared)) : asked
        let _ = sync(data)
        GeometryReader { geo in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: CGFloat(engine.columnSpacing)) {
                    ForEach(engine.columnEntries(data)) { entry in
                        switch entry {
                        case .column(let column):
                            BoardColumnView(column: column, all: data.columns, engine: engine, node: node, pluginID: pluginID,
                                            width: width, room: (compact ? Self.compactRoom : geo.size.height) - 14, adding: $adding)
                        case .gap:
                            BoardGap(size: CGSize(width: width, height: min(engine.drag?.size.height ?? 120, geo.size.height - 14)), radius: 14)
                                .modifier(BoardSpot(on: true) { engine.frames.gap = $0 })
                        }
                    }
                    if node.string("onAddColumn") != nil {
                        Button { PluginCall.run(pluginID, node.string("onAddColumn")) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                                Text(node.string("addColumnTitle") ?? "Add a list").font(theme.font(-1))
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(theme.ink2)
                            .padding(.horizontal, 4)
                        }
                        .buttonStyle(RowButtonStyle())
                        .frame(width: 180)
                        .padding(.top, 4)
                    }
                }
                .modifier(BoardSpot(on: true) { engine.frames.row = $0 })
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeight = $0 }
                // Room for the panes' own shadows, which the scroll area would cut off.
                .padding(.horizontal, 14).padding(.top, 2).padding(.bottom, 12)
                .frame(minHeight: geo.size.height, alignment: .top)
            }
            .padding(.horizontal, -14)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boardWidth = $0 }
        // On a page the board takes the room there is. In the chat it is as tall as its longest list.
        .frame(minHeight: compact ? nil : 300)
        .frame(height: compact ? min(max(rowHeight + 14, 100), Self.compactRoom) : nil)
        .overlay(alignment: .topLeading) { lifted(data, width: width) }
        .simultaneousGesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .named(Self.space))
                .updating($pressing) { _, state, _ in state = true }
                .onChanged { value in
                    if engine.drag == nil {
                        guard !engine.ignoring else { return }
                        guard engine.begin(at: value.startLocation) else { engine.ignoring = true; return }
                    }
                    engine.move(to: value.location)
                }
                .onEnded { _ in
                    engine.drop(card: { move in PluginCall.run(pluginID, node.string("onMove"), [move.json]) },
                                column: { id, index in PluginCall.run(pluginID, node.string("onColumnMove"), [.string(id), .number(Double(index))]) })
                })
        // The space the drag and every part's place are measured in. It goes on last, so the gesture is inside it.
        .coordinateSpace(.named(Self.space))
        // The press was taken away before the button came up.
        .onChange(of: pressing) { _, down in if !down { engine.cancel() } }
        .onChange(of: base) { _, _ in engine.caughtUp() }
    }

    private func sync(_ data: BoardData) {
        engine.data = data
        engine.movesCards = node.string("onMove") != nil
        engine.movesColumns = node.string("onColumnMove") != nil
    }

    @ViewBuilder private func lifted(_ data: BoardData, width: CGFloat) -> some View {
        if let drag = engine.drag {
            switch drag.kind {
            case .card:
                if let card = data.card(drag.id) {
                    BoardLift(drag: drag) { BoardCardFace(card: card, pluginID: pluginID, floating: true) }.id(drag.id)
                }
            case .column:
                if let column = data.columns.first(where: { $0.id == drag.id }) {
                    BoardLift(drag: drag) {
                        BoardColumnView(column: column, all: data.columns, engine: engine, node: node, pluginID: pluginID,
                                        width: width, room: drag.size.height, adding: .constant(nil), floating: true)
                    }
                    .id(drag.id)
                }
            }
        }
    }
}

// MARK: - A list you can put in order

/// `kea.ui.sortable({ onMove(id, index) }, rows)`: rows of the plugin's own parts, each with an `id`, dragged into a new order.
struct SortableView: View {
    let node: ViewNode
    let pluginID: String
    @State private var engine = BoardEngine()
    @GestureState private var pressing = false

    var body: some View {
        let ids = ViewNode.keys(for: node.children).map { $0.hasPrefix("id:") ? String($0.dropFirst(3)) : $0 }
        let faces = Dictionary(zip(ids, node.children), uniquingKeysWith: { a, _ in a })
        let base = BoardData(columns: [BoardColumn(id: "list", title: "", cards: ids.map { BoardCard(id: $0, title: "") })])
        let data = engine.shown(base)
        let spacing = node.number("spacing") ?? 6
        let _ = sync(data, spacing)
        VStack(spacing: CGFloat(spacing)) {
            ForEach(data.columns.first.map(engine.entries(for:)) ?? []) { entry in
                switch entry {
                case .card(let card):
                    if let face = faces[card.id] {
                        NodeView(node: face, pluginID: pluginID)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .modifier(BoardSpot(on: true) { engine.frames.cards[card.id] = $0 })
                    }
                case .gap:
                    BoardGap(size: CGSize(width: engine.drag?.size.width ?? 100, height: engine.drag?.size.height ?? 30), radius: 8)
                        .modifier(BoardSpot(on: true) { engine.frames.gap = $0 })
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(BoardSpot(on: true) { frame in
            engine.frames.columns["list"] = frame
            engine.frames.stacks["list"] = frame
        })
        .overlay(alignment: .topLeading) {
            if let drag = engine.drag, let face = faces[drag.id] {
                BoardLift(drag: drag) {
                    NodeView(node: face, pluginID: pluginID)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .id(drag.id)
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .named(BoardView.space))
                .updating($pressing) { _, state, _ in state = true }
                .onChanged { value in
                    if engine.drag == nil {
                        guard !engine.ignoring else { return }
                        guard engine.begin(at: value.startLocation) else { engine.ignoring = true; return }
                    }
                    engine.move(to: value.location)
                }
                .onEnded { _ in
                    engine.drop(card: { move in PluginCall.run(pluginID, node.string("onMove"), [.string(move.card), .number(Double(move.index))]) },
                                column: { _, _ in })
                })
        .coordinateSpace(.named(BoardView.space))
        .onChange(of: pressing) { _, down in if !down { engine.cancel() } }
        .onChange(of: ids) { _, _ in engine.caughtUp() }
    }

    private func sync(_ data: BoardData, _ spacing: Double) {
        engine.data = data
        engine.cardSpacing = spacing
        engine.movesCards = node.string("onMove") != nil
        engine.movesColumns = false
    }
}
