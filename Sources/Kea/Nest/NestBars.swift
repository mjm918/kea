import AppKit
import KeaCore
import SwiftUI

/// Opens a Mac menu under a SwiftUI button.
@MainActor
final class NestMenuPlace {
    weak var view: NSView?
    func open(_ menu: NSMenu) {
        guard let view else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 6 : -6), in: view)
    }
}

struct NestMenuMark: NSViewRepresentable {
    let place: NestMenuPlace
    func makeNSView(context: Context) -> NSView { let view = NSView(); place.view = view; return view }
    func updateNSView(_ view: NSView, context: Context) { place.view = view }
}

// MARK: - At what is picked

/// The place to write a word or two on an arrow.
private struct NestArrowWords: View {
    let session: NestSession
    let id: String
    @Environment(\.theme) private var theme
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Words on It", text: $text)
            .textFieldStyle(.plain).font(.system(size: 13))
            .focused($focused)
            .padding(.horizontal, 9)
            .frame(width: 128, height: 28)
            .background(theme.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.horizontal, 3)
            .onAppear { text = session.doc.arrows.first { $0.id == id }?.text ?? "" }
            .onSubmit { keep(); session.room.map { _ = $0.window?.makeFirstResponder($0) } }
            .onChange(of: focused) { _, on in if !on { keep() } }
            .onDisappear { keep() }
            .accessibilityLabel("Words on the arrow")
    }

    private func keep() {
        let words = text.trimmingCharacters(in: .whitespaces)
        guard let arrow = session.doc.arrows.first(where: { $0.id == id }), arrow.text != words else { return }
        session.changeArrow(id, "Words on an Arrow") { $0.text = words }
    }
}

/// The small bar over a picked piece: the few things done most. Everything else is in its menu.
struct NestMiniBar: View {
    let session: NestSession
    let mini: NestSession.Mini
    @Environment(\.theme) private var theme
    @State private var more = NestMenuPlace()

    var body: some View {
        HStack(spacing: 2) {
            if mini.using, let piece = mini.pieces.first.flatMap({ session.doc.piece($0) }) {
                used(piece)
            } else if let arrow = mini.arrow {
                NestArrowWords(session: session, id: arrow).id(arrow)
                word("Turn Around", "arrow.left.arrow.right") { session.changeArrow(arrow, "Turn Around") { swap(&$0.from, &$0.to) } }
                bin("Remove", "⌫") { session.removeArrow(arrow) }
            } else if mini.pieces.count == 1, let piece = session.doc.piece(mini.pieces[0]) {
                one(piece)
            } else {
                word("Copy", "doc.on.doc", key: "⌘C") { NestDrop.copy(session) }
                word("Duplicate", "plus.square.on.square", key: "⌘D") { session.duplicate() }
                bin("Remove \(mini.pieces.count)", "⌫") { session.remove() }
            }
        }
        .padding(4)
        .panelSurface(radius: 13)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("For what is picked")
    }

    @ViewBuilder private func one(_ piece: NestPiece) -> some View {
        let inText = session.doc.isInText(piece.id)
        switch piece.kind {
        case .live, .area:
            word("Use Page", "cursorarrow.click.2", key: "Return") { session.use(piece.id) }
            word("Open in Tab", "arrow.up.right.square") { session.open(piece) }
        case .link: word("Open in Tab", "arrow.up.right.square", key: "Return") { session.open(piece) }
        case .note, .sheet, .ready: word("Edit", "pencil", key: "Return") { session.use(piece.id) }
        case .shape: word("Write", "character.cursor.ibeam", key: "Return") { session.use(piece.id) }
        case .drawing: word("Draw", "paintbrush.pointed", key: "Return") { session.use(piece.id) }
        case .picture, .sticker: EmptyView()
        }
        if piece.kind == .shape { word("Colour", "paintpalette") { session.frameOpen = true } } else if !piece.bare {
            word("Frame", "photo.artframe") { session.frameOpen = true }
            if inText { word("Beside the Page", "arrow.right.to.line") { session.swap(piece.id) } } else { word("Into the Text", "text.insert") { session.swap(piece.id) } }
        }
        NestBarButton(name: "More", action: { if let menu = NestPieceMenu.make(for: session, piece: piece.id) { more.open(menu) } }) {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold))
        }
        .background(NestMenuMark(place: more))
        bin("Remove", "⌫") { session.remove() }
    }

    /// While a piece is in use: what only it can do, and the way out.
    @ViewBuilder private func used(_ piece: NestPiece) -> some View {
        let content = session.room?.canvas.views[piece.id]?.content
        if let sheet = (content as? NestSheetContent)?.face {
            word("Row", "plus") { sheet.addRow() }
            word("Column", "plus") { sheet.addColumn() }
            word("Add Up", "sum") { sheet.sum() }
        } else if let web = content as? NestWebContent {
            if piece.kind == .live {
                icon("Back", "chevron.left") { web.tab?.goBack() }.disabled(!(web.tab?.canGoBack ?? false))
                icon("Forward", "chevron.right") { web.tab?.goForward() }.disabled(!(web.tab?.canGoForward ?? false))
            }
            icon("Reload", "arrow.clockwise") { session.reload(piece.id) }
            word("Open in Tab", "arrow.up.right.square") { if let url = web.tab?.url ?? URL(string: piece.url) { session.open(url) } }
        }
        Button("Done") { session.room?.canvas.finishUsing() }.buttonStyle(BarButtonStyle(main: true)).padding(.horizontal, 3).help("Done (Esc)")
    }

    private func icon(_ name: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        NestBarButton(name: name, action: action) { Image(systemName: symbol).font(.system(size: 13, weight: .semibold)) }
    }

    private func word(_ name: String, _ symbol: String, key: String = "", _ action: @escaping () -> Void) -> some View {
        NestBarButton(name: name, key: key, tips: false, action: action) {
            HStack(spacing: 6) {
                Image(systemName: Symbol.filled(symbol)).font(.system(size: 12, weight: .semibold))
                Text(name).font(.system(size: 13, weight: .medium))
            }
            .padding(.horizontal, 9)
        }
        .help(key.isEmpty ? name : "\(name) (\(key))")
    }

    private func bin(_ name: String, _ key: String, _ action: @escaping () -> Void) -> some View {
        NestBarButton(name: name, key: key, action: action) { Image(systemName: "trash.fill").font(.system(size: 12.5, weight: .semibold)) }
    }
}

/// Frames, colours, corners and shadow of the picked piece. Every change shows at once on the piece itself.
struct NestFrameWindow: View {
    let session: NestSession
    let piece: NestPiece
    @Environment(\.theme) private var theme

    private static let looks: [(NestPiece.Look, String)] = [(.plain, "None"), (.line, "Thin"), (.thick, "Thick"), (.dash, "Dashed"), (.print, "Photo"), (.tape, "Tape")]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !piece.bare {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(Self.looks, id: \.0) { look, name in
                        Button { session.dress { $0.look = look } } label: {
                            VStack(spacing: 6) {
                                sample(look).frame(width: 42, height: 32)
                                Text(name).font(.system(size: 12))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 10).padding(.bottom, 7)
                            .background(theme.ink.opacity(piece.look == look ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(piece.look == look ? .isSelected : [])
                    }
                }
            }
            NestInkRow(picked: piece.ink) { ink in
                session.dress("Colour") { piece in
                    piece.ink = ink
                    // A colour is for a line: picking one on a card without a line gives it a thin one.
                    if !piece.bare, piece.look == .plain || piece.look == .print { piece.look = .line }
                }
            }
            if !piece.bare {
                HStack(spacing: 2) {
                    corner("Round", true)
                    corner("Square", false)
                }
                .padding(2)
                .background(theme.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Toggle(isOn: Binding(get: { piece.shadow }, set: { on in session.dress("Shadow") { $0.shadow = on } })) {
                    Text("Shadow").font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).controlSize(.small)
            }
        }
        .foregroundStyle(theme.ink)
        .padding(13)
        .frame(width: 244)
        .panelSurface(radius: 15)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Frame")
    }

    private func corner(_ name: String, _ round: Bool) -> some View {
        Button { session.dress("Corners") { $0.round = round } } label: {
            Text(name).font(.system(size: 12.5, weight: .medium)).frame(maxWidth: .infinity).frame(height: 26)
                .background { if piece.round == round { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: NestInk.card)).shadow(color: .black.opacity(0.14), radius: 1.5, y: 0.5) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(piece.round == round ? .isSelected : [])
    }

    @ViewBuilder private func sample(_ look: NestPiece.Look) -> some View {
        let ink = Color(nsColor: NestInk.ink(piece.ink)), card = Color(nsColor: NestInk.card)
        let shape = RoundedRectangle(cornerRadius: look == .print ? 1 : 4, style: .continuous)
        switch look {
        case .plain: shape.fill(card).shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        case .line: shape.fill(card).overlay(shape.strokeBorder(ink, lineWidth: 1.5))
        case .thick: shape.fill(card).overlay(shape.strokeBorder(ink, lineWidth: 4))
        case .dash: shape.fill(card).overlay(shape.strokeBorder(ink, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
        case .print:
            shape.fill(Color.white).shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                .overlay(alignment: .top) { Rectangle().fill(Color(red: 0.55, green: 0.66, blue: 0.72)).padding(.horizontal, 3).padding(.top, 3).padding(.bottom, 9) }
        case .tape:
            shape.fill(card).shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                .overlay(alignment: .top) { Rectangle().fill(Color(red: 0.85, green: 0.65, blue: 0.13).opacity(0.75)).frame(width: 20, height: 8).rotationEffect(.degrees(-3)).offset(y: -4) }
        }
    }
}

/// The six colours in a row.
struct NestInkRow: View {
    let picked: Int
    var size: CGFloat = 24
    let pick: (Int) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(NestInk.inks.enumerated()), id: \.offset) { number, ink in
                Button { pick(number) } label: {
                    Circle().fill(Color(nsColor: ink.color)).frame(width: size, height: size)
                        .overlay { if number == picked { Circle().stroke(theme.accent, lineWidth: 2).padding(-4) } }
                        .frame(width: size + 10, height: size + 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(ink.name)
                .accessibilityLabel(ink.name)
                .accessibilityAddTraits(number == picked ? .isSelected : [])
                if number < NestInk.inks.count - 1 { Spacer(minLength: 0) }
            }
        }
    }
}

// MARK: - In the toolbar

/// The things you can add, in the middle of the toolbar.
struct NestTools: View {
    let id: String
    @Environment(\.chrome) private var chrome
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @State private var web = NestMenuPlace()
    @State private var pictures = NestMenuPlace()

    var body: some View {
        if let session = app.nests.session(id), !session.locked {
            HStack(spacing: 0) {
                tool("Note", "note.text", "Add a note") { session.addNote() }
                tool("Sheet", "tablecells", "Add a sheet that does sums") { session.addSheet() }
                tool("Web Page", "globe", "Keep a page from your tabs") { web.open(NestPieceMenu.tabs(session)) }
                    .background(NestMenuMark(place: web))
                    .popover(isPresented: Binding(get: { session.addressOpen }, set: { session.addressOpen = $0 }), arrowEdge: .bottom) { NestAddress(session: session) }
                tool("Picture", "photo", "Add a picture or a screenshot") { pictures.open(NestPieceMenu.pictures(session)) }
                    .background(NestMenuMark(place: pictures))
                tool("Draw", "paintbrush.pointed", "Draw on the table", on: session.drawing) { session.toggleDrawing() }
                tool("Library", "star", "Stickers, shapes and ready-made pieces", on: session.shelfOpen) { session.shelfOpen.toggle() }
            }
            .padding(.horizontal, 1)
            .island()
            .noWindowDrag()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Add to the Nest")
        }
    }

    private func tool(_ name: String, _ symbol: String, _ help: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: Symbol.filled(symbol))
        }
        .buttonStyle(NestToolStyle(tint: chrome.ink.opacity(0.86), on: on))
        .help(help)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct NestToolStyle: ButtonStyle {
    var tint: Color
    var on: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 36, height: 28)
            .background(tint.opacity(on ? 0.18 : (configuration.isPressed ? 0.18 : (hovering ? 0.1 : 0))), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Types an address, to keep it as a live page or as a link.
private struct NestAddress: View {
    let session: NestSession
    @State private var address = ""

    private var url: URL? { NestMarkdown.web(address).flatMap { URL(string: $0) }.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a Web Page").font(.system(size: 13, weight: .semibold))
            TextField("Web address", text: $address).textFieldStyle(.roundedBorder).frame(width: 300).onSubmit { add(live: true) }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { session.addressOpen = false }.buttonStyle(BarButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Add Link") { add(live: false) }.buttonStyle(BarButtonStyle()).disabled(url == nil)
                Button("Add Live Page") { add(live: true) }.buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction).disabled(url == nil)
            }
        }
        .padding(14)
    }

    private func add(live: Bool) {
        guard let url else { return }
        session.addressOpen = false
        NestDrop.add(url, title: "", live: live, session: session)
    }
}
