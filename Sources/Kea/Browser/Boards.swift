import AppKit
import ImageIO
import KeaCore
import SwiftUI

/// Several boards for each desk. The sidebar shows them as a stack of cards to swipe through; a new clip asks
/// which board it goes on when there is more than one.

// MARK: Choosing a board

/// Asking which board a new clip goes on.
struct BoardPick: Identifiable {
    let id = UUID()
    let desk: String
    /// What is being added, in a few words, with its symbol.
    let adding: String
    let symbol: String
    /// The row that is picked. One past the last board: the New Board row.
    var index: Int
    /// The name of a new board is being typed.
    var naming = false
    let done: (ClipsModel.Board?) -> Void
}

extension BrowserModel {
    /// The board a new clip goes on. A desk with one board answers at once; with more, the window asks.
    /// Nil when the user backs out.
    func pickBoard(in desk: String, adding: String, symbol: String) async -> ClipsModel.Board? {
        let clips = AppModel.shared.clips
        let boards = clips.boards(in: desk)
        guard boards.count > 1 else { return boards[0] }
        // A question still open gives way to the new one.
        finishPick(nil)
        return await withCheckedContinuation { waiting in
            let index = boards.firstIndex { $0.id == clips.board(in: desk).id } ?? 0
            boardPick = BoardPick(desk: desk, adding: adding, symbol: symbol, index: index) { waiting.resume(returning: $0) }
        }
    }

    func finishPick(_ board: ClipsModel.Board?) {
        guard let pick = boardPick else { return }
        let typed = pick.naming
        boardPick = nil
        // The board that was chosen is the one the desk shows next, and the one offered first next time.
        if let board { AppModel.shared.clips.show(board) }
        pick.done(board)
        // The name box had the keys: they go back to the page.
        if typed, let web = tab?.webView { web.window?.makeFirstResponder(web) }
    }

    /// The keys of the board chooser. True when the key was used.
    func pickKey(_ event: NSEvent) -> Bool {
        guard var pick = boardPick, event.type == .keyDown else { return false }
        if pick.naming {
            // Esc goes back to the list; the rest is typing.
            guard event.keyCode == 53 else { return false }
            pick.naming = false
            boardPick = pick
            return true
        }
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        let boards = AppModel.shared.clips.boards(in: pick.desk)
        let canAdd = boards.count < ClipsModel.boardLimit
        let last = canAdd ? boards.count : boards.count - 1
        switch event.keyCode {
        case 53: finishPick(nil)
        case 36, 76:
            if pick.index < boards.count { finishPick(boards[pick.index]) } else if canAdd {
                pick.naming = true
                boardPick = pick
            }
        case 125, 48:
            pick.index = pick.index >= last ? 0 : pick.index + 1
            boardPick = pick
        case 126:
            pick.index = pick.index <= 0 ? last : pick.index - 1
            boardPick = pick
        default:
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if let number = Int(key), number >= 1, number <= min(9, boards.count) { finishPick(boards[number - 1]) } else if key == "n", canAdd {
                pick.index = boards.count
                pick.naming = true
                boardPick = pick
            }
        }
        // While it shows, every plain key is the chooser's.
        return true
    }
}

/// The chooser: the desk's boards in a short list, under the toolbar. Arrows and Return, a number, or a click.
struct BoardPickCard: View {
    let pick: BoardPick
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    private let app = AppModel.shared
    @State private var name = ""
    @FocusState private var typing: Bool

    var body: some View {
        let boards = app.clips.boards(in: pick.desk)
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add to a Board").font(theme.font(1, weight: .semibold)).foregroundStyle(theme.ink)
                HStack(spacing: 6) {
                    Image(systemName: pick.symbol).font(.system(size: 10, weight: .semibold))
                    Text(pick.adding).lineLimit(1)
                }
                .font(theme.font(-1))
                .foregroundStyle(theme.ink2)
            }
            .padding(.horizontal, 8)

            VStack(spacing: 1) {
                ForEach(Array(boards.enumerated()), id: \.element.id) { i, board in
                    let count = app.clips.count(on: board)
                    row(symbol: "square.grid.2x2.fill", title: board.name, detail: count == 0 ? "Empty" : "\(count) \(count == 1 ? "piece" : "pieces")",
                        key: i < 9 ? "\(i + 1)" : "", picked: pick.index == i && !pick.naming) { browser.finishPick(board) }
                }
                if boards.count < ClipsModel.boardLimit {
                    if pick.naming {
                        HStack(spacing: 9) {
                            Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 18)
                            TextField("Board name", text: $name)
                                .textFieldStyle(.plain)
                                .font(theme.font())
                                .focused($typing)
                                .onSubmit { create() }
                            Text("↩")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(theme.ink.opacity(0.7))
                                .frame(width: 18, height: 17)
                                .background(theme.ink.opacity(0.09), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 9)
                        .frame(height: 30)
                        .background(theme.selected, in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
                        .onAppear {
                            name = ""
                            typing = true
                        }
                    } else {
                        row(symbol: "plus", title: "New Board…", detail: "", key: "N", picked: pick.index == boards.count) {
                            var next = pick
                            next.index = boards.count
                            next.naming = true
                            browser.boardPick = next
                        }
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 320)
        .panelSurface(radius: 16)
        .shadow(color: .black.opacity(0.28), radius: 28, y: 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Add to a Board")
    }

    private func row(symbol: String, title: String, detail: String, key: String, picked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 18).foregroundStyle(theme.ink.opacity(0.8))
                Text(title).font(theme.font()).foregroundStyle(theme.ink).lineLimit(1)
                Text(detail).font(theme.font(-2)).monospacedDigit().foregroundStyle(theme.ink.opacity(0.5)).lineLimit(1).layoutPriority(-1)
                Spacer(minLength: 6)
                if !key.isEmpty {
                    Text(key)
                        .font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                        .foregroundStyle(theme.ink.opacity(0.7))
                        .frame(width: 18, height: 17)
                        .background(theme.ink.opacity(0.09), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
            }
        }
        .buttonStyle(RowButtonStyle(selected: picked))
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private func create() {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let board = app.clips.newBoard(in: pick.desk, name: typed, show: false) else { return }
        browser.finishPick(board)
    }
}

// MARK: Small pictures

extension ClipsModel {
    /// A small copy of a clip's picture, for the sidebar. Kept in memory, so swiping the stack reads no files.
    func thumbnail(_ clip: Clip) -> NSImage? {
        if let made = thumbnails[clip.id] { return made }
        guard let name = clip.image, let folder = pictures else { return nil }
        let file = folder.appendingPathComponent(name)
        var image: NSImage?
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 320]
        if let source = CGImageSourceCreateWithURL(file as CFURL, nil), let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            image = NSImage(cgImage: small, size: CGSize(width: small.width, height: small.height))
        } else {
            // A drawing (SVG) has no pixels to shrink.
            image = NSImage(contentsOf: file)
        }
        if thumbnails.count > 200 { thumbnails.removeAll() }
        thumbnails[clip.id] = image
        return image
    }
}

// MARK: The sidebar's stack

/// The Board's part of the sidebar: the desk's boards as a stack of cards. The one in front is the board in use;
/// the edges of the next ones show behind it. Swipe sideways, or click a dot, to bring another to the front.
struct ClipsSection: View {
    @Environment(\.browser) private var browser
    @Environment(\.deskPage) private var deskPage
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let app = AppModel.shared
    /// How far the fingers have pulled the front card sideways.
    @State private var pull: CGFloat = 0
    @State private var dragging = false
    @State private var width: CGFloat = 220
    @State private var watcher = SwipeWatcher(level: 1)

    private static let lift: CGFloat = 7

    private var desk: Desk { app.desks.first { $0.id == deskPage } ?? browser.desk }
    /// Each desk has a page in the sidebar; only the one in view listens for swipes.
    private var inView: Bool { deskPage == nil || deskPage == browser.deskID }

    var body: some View {
        let desk = self.desk
        let boards = app.clips.boards(in: desk)
        let index = boards.firstIndex { $0.id == app.clips.board(in: desk).id } ?? 0
        let behind = min(boards.count - 1, 2)
        let _ = connect(desk: desk.id, index: index, count: boards.count)
        VStack(spacing: 4) {
            ZStack(alignment: .top) {
                ForEach(Array(boards.enumerated()), id: \.element.id) { i, board in
                    if abs(i - index) <= 3 {
                        let place = CGFloat(i - index) + pull / max(width, 1)
                        BoardCover(board: board, depth: max(place, 0)) {
                            app.clips.show(board)
                            browser.boardOpen = true
                        }
                        .modifier(StackPlace(place: place, width: width, behind: behind, lift: Self.lift, still: reduceMotion))
                        .zIndex(Double(-place))
                        .allowsHitTesting(i == index)
                        .accessibilityHidden(i != index)
                    }
                }
            }
            .compositingGroup()
            .frame(height: BoardCover.height + CGFloat(behind) * Self.lift, alignment: .top)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            // The stack scrolls with the sections around it: its place is read from this view when a swipe starts.
            .background { PlaceMarker { watcher.marker = $0 } }
            // A drag wins over the card's own click once the pointer has moved; a plain click still opens the board.
            .highPriorityGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { drag in
                        let dx = drag.translation.width
                        if !dragging { guard abs(dx) > abs(drag.translation.height) * 1.3 else { return }; dragging = true }
                        pull = eased(dx, index: index, count: boards.count)
                    }
                    .onEnded { drag in
                        if dragging { settle(desk: desk.id, index: index, count: boards.count, speed: drag.velocity.width) }
                        dragging = false
                    }
            )
            .animation(theme.spring, value: index)
            .animation(theme.spring, value: boards.count)

            if boards.count > 1 {
                HStack(spacing: 0) {
                    ForEach(boards) { board in
                        BoardDot(board: board, current: board.id == boards[index].id)
                    }
                }
                .frame(height: 12)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Boards")
            }
        }
        .padding(.horizontal, 2)
        .padding(.top, 1)
        .onAppear { if inView { watcher.start() } }
        .onDisappear { watcher.stop() }
        .onChange(of: inView) { _, shown in if shown { watcher.start() } else { watcher.stop() } }
    }

    /// Pulling past the first or the last board gives way only a little.
    private func eased(_ distance: CGFloat, index: Int, count: Int) -> CGFloat {
        let pastEnd = (index == 0 && distance > 0) || (index == count - 1 && distance < 0)
        return min(max(pastEnd ? distance * 0.2 : distance, -width), width)
    }

    private func connect(desk: String, index: Int, count: Int) {
        watcher.moved = { step in
            let pastEnd = (index == 0 && pull + step > 0) || (index == count - 1 && pull + step < 0)
            pull = min(max(pull + (pastEnd ? step * 0.2 : step), -width), width)
        }
        watcher.ended = { speed in settle(desk: desk, index: index, count: count, speed: speed) }
        watcher.stepped = { by in withAnimation(theme.spring) { _ = app.clips.step(by, in: desk) } }
    }

    private func settle(desk: String, index: Int, count: Int, speed: CGFloat) {
        let by = SwipeMath.target(pull: pull, speed: speed, index: index, count: count, width: width) - index
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : theme.spring) {
            pull = 0
            if by != 0 { app.clips.step(by, in: desk) }
        }
    }
}

/// Where a card sits in the stack. 0 is the front; 1 and 2 are behind, a little higher and smaller;
/// below 0 the card is on its way out to the side.
private struct StackPlace: ViewModifier {
    let place: CGFloat
    let width: CGFloat
    let behind: Int
    let lift: CGFloat
    /// Reduce Motion: cards change places without flying or turning.
    let still: Bool

    func body(content: Content) -> some View {
        let depth = max(place, 0)
        let out = min(max(place, -1), 0)
        let shown = min(depth, CGFloat(behind))
        content
            .scaleEffect(1 - 0.055 * min(depth, 3), anchor: .top)
            .rotationEffect(.degrees(still ? 0 : Double(out) * 5), anchor: .bottom)
            .offset(x: still ? 0 : out * (width + 28), y: (CGFloat(behind) - shown) * lift)
            // A card on its way out stays solid, so the one under it does not show through. Without motion it fades instead.
            .opacity(place <= -1 ? 0 : (out < 0 ? (still ? Double(1 + out) : 1) : Double(max(0, 1 - max(0, depth - CGFloat(behind))))))
    }
}

/// One board as a card: its name, how much is on it, and its newest pieces.
private struct BoardCover: View {
    let board: ClipsModel.Board
    /// 0 in front. Cards behind are a little fainter.
    let depth: CGFloat
    let open: () -> Void
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    private let app = AppModel.shared
    @State private var hovering = false

    static let height: CGFloat = 98

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let all = app.clips.clips(on: board)
        let only = app.clips.boards(in: board.desk).count == 1
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "square.grid.2x2.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.ink.opacity(0.7))
                    Text(board.name).font(theme.font(weight: .semibold)).foregroundStyle(theme.ink).lineLimit(1)
                    Spacer(minLength: 4)
                    if !all.isEmpty {
                        Text("\(all.count)").font(theme.font(-2)).monospacedDigit().foregroundStyle(theme.ink.opacity(0.5))
                    }
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(theme.ink.opacity(hovering ? 0.75 : 0.35))
                }
                if all.isEmpty {
                    Text("Select text and press ⌃⌘C, or right-click a picture, to keep it here.")
                        .font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.5))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    HStack(spacing: 6) {
                        ForEach(all.prefix(all.count > 4 ? 3 : 4)) { clip in CoverTile(clip: clip) }
                        if all.count > 4 {
                            Text("+\(all.count - 3)")
                                .font(theme.font(-1, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(theme.ink.opacity(0.6))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(theme.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Self.height)
            .background(theme.ink.opacity((hovering ? 0.11 : 0.085) - 0.02 * min(depth, 2)), in: shape)
            // A card hides the ones under it: it clears its own shape before it draws, so nothing shows through.
            .background(shape.fill(.black).blendMode(.destinationOut))
            .overlay(shape.strokeBorder(theme.ink.opacity(0.09), lineWidth: 0.5))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .clear], startPoint: .top, endPoint: .center), lineWidth: 0.5))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open \(only ? "the Board" : "“\(board.name)”") (⌃⌘B)")
        .accessibilityLabel("\(board.name), \(all.count) \(all.count == 1 ? "piece" : "pieces")")
        .accessibilityHint("Opens the board")
        .contextMenu {
            Button("Open", action: open)
            Button("New Note") {
                app.clips.show(board)
                app.clips.addNote(desk: board.desk, board: board.id)
                browser.boardOpen = true
            }
            Divider()
            Button("New Board") { browser.newBoard(in: board.desk) }
                .disabled(app.clips.boards(in: board.desk).count >= ClipsModel.boardLimit)
            Button("Rename…") { browser.boardRenaming = board }
            Button("Delete Board…") { browser.boardDeleting = board }
                .disabled(only)
        }
    }
}

extension BrowserModel {
    /// Makes a board, shows it, and asks for its name.
    func newBoard(in desk: String) {
        var made: ClipsModel.Board?
        withAnimation(AppModel.shared.theme.spring) { made = AppModel.shared.clips.newBoard(in: desk) }
        guard let made else { AppModel.shared.toast("A desk can have up to \(ClipsModel.boardLimit) boards."); return }
        boardRenaming = made
    }
}

/// One of a board's pieces, small: a picture, or the first words.
private struct CoverTile: View {
    let clip: ClipsModel.Clip
    @Environment(\.theme) private var theme
    private let app = AppModel.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Group {
            if clip.isPicture, let image = app.clips.thumbnail(clip) {
                Color.clear.overlay { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }
            } else {
                Text(clip.isNote ? (clip.text.isEmpty ? "Empty note" : clip.text) : (clip.isPicture ? "Picture" : clip.text))
                    .font(.system(size: 8.5))
                    .lineSpacing(0.5)
                    .foregroundStyle(theme.ink.opacity(0.7))
                    .multilineTextAlignment(.leading)
                    .padding(5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(theme.ink.opacity(0.06))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(shape)
        .overlay(shape.strokeBorder(theme.ink.opacity(0.08), lineWidth: 0.5))
        .onDrag { NestDrop.clipProvider(clip) }
    }
}

/// One dot per board under the stack. Clicking it brings that board to the front.
private struct BoardDot: View {
    let board: ClipsModel.Board
    let current: Bool
    @Environment(\.theme) private var theme
    private let app = AppModel.shared
    @State private var hovering = false

    var body: some View {
        Button { withAnimation(theme.spring) { app.clips.show(board) } } label: {
            Circle()
                .fill(theme.ink.opacity(current ? 0.9 : (hovering ? 0.6 : 0.3)))
                .frame(width: 5, height: 5)
                .scaleEffect(hovering && !current ? 1.4 : 1)
                .frame(width: 9, height: 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.15), value: hovering)
        .help(board.name)
        .accessibilityLabel("Show the \(board.name) board")
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}
