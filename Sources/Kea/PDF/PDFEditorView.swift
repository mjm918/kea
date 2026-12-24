import AppKit
import PDFKit
import SwiftUI

/// The PDF editor, shown over a tab whose page is a PDF: a title row (name, page, zoom, save, search),
/// a row of tools, a side panel (pages, outline, marks) and the pages.
struct PDFEditorView: View {
    @Bindable var model: PDFEditorModel
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            PDFTitleBar(model: model)
            Rectangle().fill(theme.line).frame(height: 1)
            // A PDF that came with a mail can go back to its sender, filled in and signed.
            MailPDFStrip(model: model)
            if !model.locked {
                PDFToolBar(model: model)
                Rectangle().fill(theme.line).frame(height: 1)
            }
            HStack(spacing: 0) {
                if let side = model.sidebar, !model.locked {
                    PDFSidePanel(model: model, side: side)
                        .frame(width: 196)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    Rectangle().fill(theme.line).frame(width: 1)
                }
                if model.locked {
                    PDFLockedView(model: model)
                } else {
                    PDFCanvasHost(canvas: model.canvas)
                }
            }
            .clipped()
        }
        // Inside the page only: spread up under the title bar, the fill takes the top bar's clicks.
        .background(theme.ground, ignoresSafeAreaEdges: [])
        .animation(theme.spring, value: model.sidebar)
        .sheet(isPresented: $model.signing) { PDFSignaturePad(model: model).environment(\.theme, theme) }
    }
}

struct PDFCanvasHost: NSViewRepresentable {
    let canvas: PDFCanvas

    func makeNSView(context: Context) -> PDFCanvas { canvas }
    func updateNSView(_ view: PDFCanvas, context: Context) {}
}

// MARK: Title row

struct PDFTitleBar: View {
    @Bindable var model: PDFEditorModel
    @Environment(\.theme) private var theme
    @State private var pageText = "1"
    @FocusState private var searching: Bool

    var body: some View {
        // The row sheds what it can do without as the window narrows: words first, then the zoom buttons.
        ViewThatFits(in: .horizontal) {
            row(name: 260, words: true, zooms: true, search: 200)
            row(name: 180, words: false, zooms: true, search: 150)
            row(name: 120, words: false, zooms: false, search: 120)
            row(name: 70, words: false, zooms: false, search: 96)
        }
        .padding(.horizontal, 10)
        .frame(height: 42)
        .onAppear { pageText = "\(model.pageIndex + 1)" }
        .onChange(of: model.pageIndex) { _, index in pageText = "\(index + 1)" }
    }

    private func row(name width: CGFloat, words: Bool, zooms: Bool, search wide: CGFloat) -> some View {
        HStack(spacing: 6) {
            Button { model.sidebar = model.sidebar == nil ? .pages : nil } label: { Image(systemName: "sidebar.squares.left") }
                .buttonStyle(IconButtonStyle(tint: theme.ink))
                .help("Show or hide the side panel")
                .disabled(model.locked)
            Text(model.name)
                .font(theme.font(1, weight: .semibold)).foregroundStyle(theme.ink)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: width, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            if model.dirty {
                if words {
                    Text("Edited").font(theme.font(-1)).foregroundStyle(theme.ink2).fixedSize()
                } else {
                    Circle().fill(theme.ink2).frame(width: 6, height: 6).help("Edited: there are changes to save")
                }
            }
            if !model.locked { pager(words: words).padding(.leading, words ? 8 : 2) }
            Spacer(minLength: 8)
            if !model.locked {
                if zooms { zoom }
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink)).help("\(model.undoName) (⌘Z)").disabled(!model.canUndo)
                Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink)).help("\(model.redoName) (⇧⌘Z)").disabled(!model.canRedo)
                more
                Button { model.printOut() } label: { Image(systemName: "printer.fill") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Print (⌘P)")
                Button("Save") { model.save() }
                    .buttonStyle(BarButtonStyle(main: true)).fixedSize().help("Save (⌘S)")
                search(wide: wide).padding(.leading, 4)
            }
        }
    }

    private func pager(words: Bool) -> some View {
        HStack(spacing: 4) {
            if words { Text("Page").foregroundStyle(theme.ink2).fixedSize() }
            TextField("", text: $pageText)
                .textFieldStyle(.plain).multilineTextAlignment(.center).monospacedDigit()
                .frame(width: 34, height: 22)
                .background(theme.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onSubmit {
                    if let number = Int(pageText.trimmingCharacters(in: .whitespaces)) { model.go(toPage: number - 1) }
                    pageText = "\(model.pageIndex + 1)"
                    model.canvas.takeKeyboard()
                }
                .help("Type a page number and press Return")
            Text(words ? "of \(model.pageCount)" : "/ \(model.pageCount)").foregroundStyle(theme.ink2).monospacedDigit().fixedSize()
        }
        .font(theme.font())
    }

    private var zoom: some View {
        HStack(spacing: 0) {
            Button { model.zoom(by: 1 / 1.2) } label: { Image(systemName: "minus") }
                .buttonStyle(IconButtonStyle(tint: theme.ink, size: 26, iconSize: 12)).help("Zoom out (⌘−)")
            Menu {
                Button("Fit Width") { model.fitWidth() }
                Divider()
                ForEach([50, 75, 100, 125, 150, 200, 400], id: \.self) { percent in
                    Button("\(percent)%") { model.zoom(to: CGFloat(percent) / 100) }
                }
            } label: {
                Text("\(Int((model.zoom * 100).rounded()))%").font(theme.font()).monospacedDigit().foregroundStyle(theme.ink)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .frame(minWidth: 44)
            .help("Zoom")
            Button { model.zoom(by: 1.2) } label: { Image(systemName: "plus") }
                .buttonStyle(IconButtonStyle(tint: theme.ink, size: 26, iconSize: 12)).help("Zoom in (⌘+)")
        }
    }

    private var more: some View {
        Menu {
            Button("Save As…") { model.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
            Menu("Export a Copy") {
                Button("With the Marks Made Part of the Page…") { model.export(.flat) }
                Button("Smaller, for Sending…") { model.export(.small) }
                Button("Locked with a Password…") { model.export(.locked) }
            }
            Divider()
            Button("Rotate Left") { model.rotate(model.targetPages, by: -90) }
            Button("Rotate Right") { model.rotate(model.targetPages, by: 90) }
            Divider()
            Menu("Show Pages") {
                Button("One Below the Other") { model.canvas.displayMode = .singlePageContinuous; model.canvas.marksChanged() }
                Button("One at a Time") { model.canvas.displayMode = .singlePage; model.canvas.marksChanged() }
                Button("Two Side by Side") { model.canvas.displayMode = .twoUpContinuous; model.canvas.marksChanged() }
            }
            Divider()
            Button("Close the Editor") { model.close() }
        } label: {
            Image(systemName: "ellipsis.circle.fill").font(.system(size: 15, weight: .medium)).foregroundStyle(theme.ink)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .frame(width: 30, height: 30)
        .help("More: save as, export, rotate, close")
    }

    private func search(wide: CGFloat) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(theme.ink2)
            TextField("Search", text: $model.query)
                .textFieldStyle(.plain).font(theme.font())
                .focused($searching)
                .onSubmit { model.nextMatch(NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }
                .onChange(of: model.query) { model.search() }
                .onExitCommand {
                    model.endSearch()
                    model.canvas.takeKeyboard()
                }
            if model.query.count > 1 {
                Text(model.matches.isEmpty ? "None" : "\(model.matchIndex + 1) of \(model.matches.count)")
                    .font(theme.font(-2)).foregroundStyle(theme.ink2).monospacedDigit().fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .frame(width: wide, height: 26)
        .background(theme.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .help("Search this PDF (⌘F). Return goes to the next match, ⇧Return to the one before.")
        .onChange(of: model.searchFocus) { searching = true }
    }
}

// MARK: Tools row

struct PDFToolButton: View {
    let symbol: String
    let help: String
    var selected = false
    let action: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(theme.ink.opacity(enabled ? (selected ? 1 : 0.82) : 0.35))
                .frame(width: 30, height: 28)
                .background(selected ? theme.selected : (hovering && enabled ? theme.hover : .clear), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .animation(.easeOut(duration: 0.12), value: selected)
    }
}

struct PDFToolBar: View {
    @Bindable var model: PDFEditorModel
    @Environment(\.theme) private var theme
    @State private var hasSignature = PDFSignature.isKept

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                tool(.select)
                gap
                tool(.highlight)
                tool(.underline)
                tool(.strike)
                gap
                tool(.draw)
                tool(.text)
                tool(.note)
                gap
                tool(.rectangle)
                tool(.oval)
                tool(.line)
                tool(.arrow)
                gap
                sign
                PDFToolButton(symbol: "photo.fill", help: "Picture: choose one, then click where it goes", selected: isWaitingPicture) { model.choosePicture() }
                gap
                tool(.cover)
                tool(.redact)
                if model.mayMark {
                    if model.family != nil {
                        gap
                        options.transition(.opacity)
                    }
                    extras
                } else {
                    gap
                    Text("The owner of this PDF does not allow changes.").font(theme.font(-1)).foregroundStyle(theme.ink2).padding(.leading, 4)
                }
            }
            .padding(.horizontal, 10)
            .animation(theme.spring, value: model.family)
        }
        .frame(height: 40)
        .onChange(of: model.signing) { hasSignature = PDFSignature.isKept }
        .onChange(of: AppModel.shared.settings.signatureKept) { hasSignature = PDFSignature.isKept }
    }

    private var gap: some View { Rectangle().fill(theme.line).frame(width: 1, height: 18).padding(.horizontal, 5) }

    private var isWaitingPicture: Bool { if case .picture = model.waiting { return true } else { return false } }
    private var isWaitingSignature: Bool { if case .signature = model.waiting { return true } else { return false } }

    private func tool(_ tool: PDFTool) -> some View {
        PDFToolButton(symbol: tool.symbol, help: "\(tool.name) (\(tool.key)): \(tool.help)", selected: model.tool == tool) { model.pick(tool) }
            .disabled(!model.mayMark && tool != .select)
    }

    @ViewBuilder private var sign: some View {
        if hasSignature {
            Menu {
                Button("Use My Signature") {
                    Task {
                        if let kept = await PDFSignature.saved() { model.useSignature(kept, remember: false) } else {
                            // Still marked as kept: the vault stayed locked. Not marked: the vault had none.
                            AppModel.shared.toast(PDFSignature.isKept ? "Unlock your vault to use your signature." : "No signature is kept. Draw a new one.")
                            hasSignature = PDFSignature.isKept
                        }
                    }
                }
                Button("Draw a New One…") { model.signing = true }
                Divider()
                Button("Forget My Signature") {
                    Task {
                        if await PDFSignature.forget() { AppModel.shared.toast("Signature forgotten") } else { AppModel.shared.toast("Unlock your vault to forget your signature.") }
                        hasSignature = PDFSignature.isKept
                    }
                }
            } label: {
                Image(systemName: "signature").font(.system(size: 14, weight: .medium)).foregroundStyle(theme.ink)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .frame(width: 30, height: 28)
            .background(isWaitingSignature ? theme.selected : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .help("Sign: use your saved signature, or draw a new one")
            .disabled(!model.mayMark)
        } else {
            PDFToolButton(symbol: "signature", help: "Sign: draw your signature, then click where it goes", selected: isWaitingSignature) { model.signing = true }
                .disabled(!model.mayMark)
        }
    }

    private static func same(_ a: NSColor, _ b: NSColor) -> Bool {
        guard let x = a.usingColorSpace(.sRGB), let y = b.usingColorSpace(.sRGB) else { return false }
        return abs(x.redComponent - y.redComponent) < 0.02 && abs(x.greenComponent - y.greenComponent) < 0.02 && abs(x.blueComponent - y.blueComponent) < 0.02
    }

    private static let colourNames = ["Yellow", "Green", "Blue", "Pink", "Red", "Black"]

    @ViewBuilder private var options: some View {
        let style = model.style
        let family = model.family
        HStack(spacing: 3) {
            ForEach(Array(PDFEditorModel.palette.enumerated()), id: \.offset) { index, colour in
                Button { model.setColour(colour) } label: {
                    Circle().fill(Color(nsColor: colour))
                        .frame(width: 14, height: 14)
                        .overlay(Circle().strokeBorder(theme.ink.opacity(0.25), lineWidth: 0.5))
                        .overlay(Circle().strokeBorder(theme.ink.opacity(0.85), lineWidth: 1.5).padding(-3).opacity(Self.same(colour, style.colour) ? 1 : 0))
                        .frame(width: 22, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Self.colourNames[index])
            }
            if family == .draw || family == .shape {
                Menu {
                    ForEach(PDFEditorModel.widths, id: \.self) { width in Button("\(Int(width)) pt") { model.setWidth(width) } }
                } label: {
                    Text("\(Int(style.width.rounded())) pt").font(theme.font()).monospacedDigit().foregroundStyle(theme.ink)
                }
                .menuStyle(.button).buttonStyle(.plain).fixedSize().padding(.leading, 6)
                .help("Line width")
            }
            if family == .text {
                Menu {
                    ForEach(PDFEditorModel.sizes, id: \.self) { size in Button("\(Int(size)) pt") { model.setSize(size) } }
                } label: {
                    Text("\(Int(style.size.rounded())) pt").font(theme.font()).monospacedDigit().foregroundStyle(theme.ink)
                }
                .menuStyle(.button).buttonStyle(.plain).fixedSize().padding(.leading, 6)
                .help("Text size")
            }
            if family == .shape, canFill {
                Toggle("Fill", isOn: Binding(get: { style.filled }, set: { model.setFilled($0) }))
                    .toggleStyle(.checkbox).font(theme.font()).padding(.leading, 6)
                    .help("Fill the shape with a light tone of its colour")
            }
        }
    }

    private var canFill: Bool {
        if let mark = model.selected { return ["Square", "Circle"].contains(mark.type ?? "") }
        return model.tool == .rectangle || model.tool == .oval
    }

    @ViewBuilder private var extras: some View {
        if model.hasWords, model.tool == .select {
            gap
            Button("Replace Words") { model.replaceSelectedWords() }
                .buttonStyle(BarButtonStyle())
                .help("Cover the selected words and type new ones over them. The old words stay inside the file: use Redact to remove words for good.")
        }
        if let mark = model.selected, PDFEditorModel.canEdit(mark) {
            gap
            PDFToolButton(symbol: "trash.fill", help: "Delete the selected mark (⌫)") { model.deleteSelected() }
        }
        if model.redactionCount > 0 {
            gap
            Button(model.redactionCount == 1 ? "Apply 1 Redaction" : "Apply \(model.redactionCount) Redactions") { model.confirmRedactions() }
                .buttonStyle(BarButtonStyle(main: true))
                .help("Remove what is under the marks from the file for good")
        }
    }
}

// MARK: Side panel

struct PDFSidePanel: View {
    @Bindable var model: PDFEditorModel
    let side: PDFEditorModel.PDFSidebar
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                tab(.pages, "square.on.square", "Pages")
                tab(.outline, "list.bullet", "Outline")
                tab(.notes, "text.bubble.fill", "Marks and notes")
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 38)
            switch side {
            case .pages: PDFPagesList(model: model)
            case .outline: PDFOutlineList(model: model)
            case .notes: PDFNotesList(model: model)
            }
        }
    }

    private func tab(_ which: PDFEditorModel.PDFSidebar, _ symbol: String, _ name: String) -> some View {
        PDFToolButton(symbol: symbol, help: name, selected: side == which) { model.sidebar = which }
    }
}

struct PDFThumb: View {
    let image: NSImage?
    let number: Int
    let current: Bool
    let picked: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Rectangle().fill(.white).aspectRatio(0.707, contentMode: .fit)
                }
            }
            .frame(maxWidth: 128, maxHeight: 166)
            .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
            .overlay(Rectangle().strokeBorder(current ? theme.accent : .clear, lineWidth: 2).padding(-2))
            Text("\(number)").font(theme.font(-2)).foregroundStyle(theme.ink2).monospacedDigit()
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(picked ? theme.selected : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
    }
}

struct PDFPagesList: View {
    @Bindable var model: PDFEditorModel
    @Environment(\.theme) private var theme
    @Environment(\.browser) private var browser
    @State private var anchor: Int?

    var body: some View {
        // Read so the list is laid out again after any change to the document.
        let _ = model.revision
        let pages = model.pages
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        // A row belongs to its page, not to its place: a page that moves keeps its picture.
                        ForEach(Array(pages.enumerated()), id: \.element) { index, page in
                            PDFThumb(image: model.thumbnail(of: page), number: index + 1, current: index == model.pageIndex, picked: model.pickedPages.contains(index))
                                .onAppear { model.showThumbnail(of: page) }
                                .onDisappear { model.hideThumbnail(of: page) }
                                .onTapGesture { click(index) }
                                .contextMenu { menu(for: index) }
                                .draggable("kea-pdf-page:\(index)")
                                // A page dragged here moves. A PDF dropped here adds its pages after this one;
                                // any other file opens in a tab of its own.
                                .onDrop(of: RowDropDelegate.kinds, delegate: RowDropDelegate(browser: browser, files: { files in
                                    let papers = files.filter { $0.pathExtension.lowercased() == "pdf" }
                                    if !papers.isEmpty, model.mayMark { model.insertPages(from: papers, after: index) }
                                    FileDrop.open(model.mayMark ? files.filter { !papers.contains($0) } : files, in: browser)
                                }) { text in
                                    guard text.hasPrefix("kea-pdf-page:"), let from = Int(text.dropFirst("kea-pdf-page:".count)) else { return }
                                    let moving = model.pickedPages.contains(from) ? IndexSet(model.pickedPages) : IndexSet(integer: from)
                                    model.move(moving, to: index > from ? index + 1 : index)
                                })
                        }
                    }
                    .padding(8)
                }
                .onChange(of: model.pageIndex) { _, index in
                    guard let page = model.document.page(at: index) else { return }
                    withAnimation(theme.spring) { proxy.scrollTo(page) }
                }
            }
            Rectangle().fill(theme.line).frame(height: 1)
            HStack(spacing: 2) {
                Menu {
                    Button("Blank Page") { model.insertBlank(after: model.targetPages.last ?? model.pageIndex) }
                    Button("Pages from a File…") { model.insertFile(after: model.targetPages.last ?? model.pageIndex) }
                } label: {
                    Image(systemName: "plus").font(.system(size: 13, weight: .medium)).foregroundStyle(theme.ink)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().frame(width: 28, height: 28)
                .help("Add a blank page or pages from another PDF, after the page on show")
                Button { model.deletePages(model.targetPages) } label: { Image(systemName: "minus") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink, size: 28, iconSize: 13)).help("Delete the picked pages")
                Spacer()
                Button { model.rotate(model.targetPages, by: -90) } label: { Image(systemName: "rotate.left") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink, size: 28, iconSize: 13)).help("Rotate left")
                Button { model.rotate(model.targetPages, by: 90) } label: { Image(systemName: "rotate.right") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink, size: 28, iconSize: 13)).help("Rotate right")
            }
            .padding(.horizontal, 8)
            .frame(height: 36)
            .disabled(!model.mayChangePages)
        }
    }

    /// A click picks the page and shows it. ⌘-click adds or drops one; ⇧-click picks a run.
    private func click(_ index: Int) {
        let keys = NSEvent.modifierFlags
        if keys.contains(.command) {
            if model.pickedPages.contains(index) { model.pickedPages.remove(index) } else { model.pickedPages.insert(index) }
            anchor = index
        } else if keys.contains(.shift), let anchor {
            model.pickedPages = Set(min(anchor, index)...max(anchor, index))
        } else {
            model.pickedPages = [index]
            anchor = index
            model.go(toPage: index)
        }
    }

    @ViewBuilder private func menu(for index: Int) -> some View {
        let these = model.pickedPages.contains(index) ? model.pickedPages.sorted() : [index]
        Button("Rotate Left") { model.rotate(these, by: -90) }
        Button("Rotate Right") { model.rotate(these, by: 90) }
        Divider()
        Button("Duplicate") { model.duplicate(these) }
        Button("Add a Blank Page After") { model.insertBlank(after: these.last ?? index) }
        Button("Add Pages from a File…") { model.insertFile(after: these.last ?? index) }
        Button(these.count == 1 ? "Save This Page As…" : "Save These Pages As…") { model.extract(these) }
        Divider()
        Button("Move Up") { model.move(IndexSet(these), to: max((these.first ?? index) - 1, 0)) }.disabled((these.first ?? 0) == 0)
        Button("Move Down") { model.move(IndexSet(these), to: min((these.last ?? index) + 2, model.pageCount)) }.disabled((these.last ?? 0) >= model.pageCount - 1)
        Divider()
        Button(these.count == 1 ? "Delete Page" : "Delete Pages") { model.deletePages(these) }
    }
}

struct PDFOutlineNode: Identifiable {
    let id = UUID()
    let label: String
    let item: PDFOutline
    var children: [PDFOutlineNode]?

    @MainActor static func under(_ parent: PDFOutline) -> [PDFOutlineNode] {
        (0..<parent.numberOfChildren).compactMap { parent.child(at: $0) }.map { item in
            let below = under(item)
            return PDFOutlineNode(label: item.label ?? "Untitled", item: item, children: below.isEmpty ? nil : below)
        }
    }
}

struct PDFOutlineList: View {
    let model: PDFEditorModel
    @Environment(\.theme) private var theme
    @State private var nodes: [PDFOutlineNode] = []

    var body: some View {
        Group {
            if nodes.isEmpty {
                PDFEmptyNote(text: "This PDF has no outline.")
            } else {
                List(nodes, children: \.children) { node in
                    Button {
                        if let place = node.item.destination { model.canvas.go(to: place) } else if let action = node.item.action { model.canvas.perform(action) }
                    } label: {
                        Text(node.label).font(theme.font()).foregroundStyle(theme.ink).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .onAppear { if let root = model.document.outlineRoot { nodes = PDFOutlineNode.under(root) } }
    }
}

struct PDFEmptyNote: View {
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        Text(text).font(theme.font()).foregroundStyle(theme.ink2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 14).padding(.top, 8)
    }
}

struct PDFNotesList: View {
    @Bindable var model: PDFEditorModel
    @Environment(\.theme) private var theme

    var body: some View {
        let _ = model.revision
        let notes = model.notes
        if notes.isEmpty {
            PDFEmptyNote(text: "No marks yet. Highlights, notes, drawings and text boxes are listed here.")
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                        Button { model.show(note.mark) } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: Self.symbol(note.mark)).font(.system(size: 12, weight: .medium)).foregroundStyle(theme.ink2).frame(width: 16, height: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(Self.words(note.mark)).font(theme.font()).foregroundStyle(theme.ink).lineLimit(2).multilineTextAlignment(.leading)
                                    Text("Page \(note.page + 1)").font(theme.font(-2)).foregroundStyle(theme.ink2)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 5)
                        }
                        .buttonStyle(RowButtonStyle(selected: model.selected === note.mark))
                    }
                }
                .padding(6)
            }
        }
    }

    static func symbol(_ mark: PDFAnnotation) -> String {
        switch mark.type ?? "" {
        case "Highlight": "highlighter"
        case "Underline": "underline"
        case "StrikeOut": "strikethrough"
        case "Ink": "scribble"
        case "FreeText": "character.textbox"
        case "Text": "note.text"
        case "Square": "rectangle"
        case "Circle": "circle"
        case "Line": "line.diagonal"
        case "Stamp": "photo.fill"
        default: "pencil"
        }
    }

    static func words(_ mark: PDFAnnotation) -> String {
        if let own = mark.contents?.trimmingCharacters(in: .whitespacesAndNewlines), !own.isEmpty { return own }
        let kind = mark.type ?? ""
        if ["Highlight", "Underline", "StrikeOut"].contains(kind),
           let under = mark.page?.selection(for: mark.bounds)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !under.isEmpty {
            return under.replacingOccurrences(of: "\n", with: " ")
        }
        switch kind {
        case "Ink": return "Drawing"
        case "FreeText": return "Text"
        case "Text": return "Note"
        case "Square": return "Rectangle"
        case "Circle": return "Oval"
        case "Line": return "Line"
        case "Stamp": return "Picture"
        case "StrikeOut": return "Strikethrough"
        default: return kind
        }
    }
}

// MARK: A locked file

struct PDFLockedView: View {
    @Bindable var model: PDFEditorModel
    @Environment(\.theme) private var theme
    @State private var password = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "lock.fill").font(.system(size: 26)).foregroundStyle(theme.ink2)
            Text("This PDF is locked").font(theme.font(7, weight: .semibold, title: true)).foregroundStyle(theme.ink)
            Text("Type its password to open it.").font(theme.font()).foregroundStyle(theme.ink2)
            HStack(spacing: 8) {
                SecureField("Password", text: $password)
                    .textFieldStyle(.plain).font(theme.font())
                    .padding(.horizontal, 8).frame(width: 220, height: 26)
                    .background(theme.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .focused($focused)
                    .onSubmit { model.unlock(password) }
                Button("Unlock") { model.unlock(password) }.buttonStyle(BarButtonStyle(main: true)).disabled(password.isEmpty)
            }
            .padding(.top, 4)
            if model.wrongPassword { Text("That password did not open it.").font(theme.font(-1)).foregroundStyle(theme.ink2) }
        }
        .frame(maxWidth: 420, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { focused = true }
    }
}

// MARK: Signature

struct PDFSignaturePad: View {
    let model: PDFEditorModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @State private var strokes: [[CGPoint]] = []
    @State private var drawing = false
    /// Ticked when there is a vault to keep it in. Without one, ticking it sets the vault up.
    @State private var remember = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sign").font(theme.font(1, weight: .semibold))
            Text("Draw your signature with the trackpad or mouse. Then click the page where it goes.")
                .font(theme.font()).foregroundStyle(.secondary)
            Canvas { context, size in
                var line = Path()
                line.move(to: CGPoint(x: 24, y: size.height - 44))
                line.addLine(to: CGPoint(x: size.width - 24, y: size.height - 44))
                context.stroke(line, with: .color(.black.opacity(0.18)), lineWidth: 1)
                for stroke in strokes where !stroke.isEmpty {
                    var path = Path()
                    path.move(to: stroke[0])
                    for point in stroke.dropFirst() { path.addLine(to: point) }
                    context.stroke(path, with: .color(.black), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(width: 460, height: 180)
            .background(.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if drawing, !strokes.isEmpty { strokes[strokes.count - 1].append(value.location) } else {
                        drawing = true
                        strokes.append([value.location])
                    }
                }
                .onEnded { _ in drawing = false })
            Toggle("Keep it in my vault", isOn: $remember).toggleStyle(.checkbox).font(theme.font())
                .help("Your signature is sealed with your passwords. Kea asks for Touch ID or your master password before it uses it.")
                .onAppear {
                    Vault.shared.start()
                    remember = Vault.shared.state != .none
                }
            HStack(spacing: 8) {
                Button("Clear") { strokes = [] }.buttonStyle(BarButtonStyle()).disabled(strokes.isEmpty)
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(BarButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Use") {
                    if let made = Self.signature(from: strokes) { model.useSignature(made, remember: remember) }
                    dismiss()
                }
                .buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction)
                .disabled(strokes.allSatisfy { $0.count < 2 })
            }
        }
        .padding(18)
    }

    /// The drawing, cropped to its ink, one unit wide, y going up as on a PDF page.
    static func signature(from strokes: [[CGPoint]]) -> PDFSignature? {
        let all = strokes.flatMap { $0 }
        guard all.count > 1, let left = all.map(\.x).min(), let right = all.map(\.x).max(), let top = all.map(\.y).min(), let bottom = all.map(\.y).max() else { return nil }
        let width = max(right - left, 1)
        let lines = strokes.filter { $0.count > 1 }.map { $0.map { [Double(($0.x - left) / width), Double((bottom - $0.y) / width)] } }
        return PDFSignature(strokes: lines, ratio: Double(max(bottom - top, 1) / width))
    }
}

// MARK: The offer on a PDF page

/// On a page that is a PDF: one button that opens it in the editor.
struct PDFOfferBar: View {
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    private let app = AppModel.shared

    var body: some View {
        if let tab = browser.tab, tab.isPDF, tab.pdf == nil, tab.fileShown == nil, browser.currentSplit == nil, tab.loadError == nil,
           app.host.registry.panels(.pageLayer).contains(where: { $0.1.content == .native("pdf-editor") }) {
            HStack(spacing: 10) {
                Image(systemName: "doc.richtext.fill").font(.system(size: 13, weight: .medium)).foregroundStyle(theme.ink2)
                Text("PDF").font(theme.font(weight: .medium)).foregroundStyle(theme.ink)
                Button(tab.pdfOpening ? "Opening…" : "Edit PDF") { tab.editPDF() }
                    .buttonStyle(BarButtonStyle(main: true))
                    .disabled(tab.pdfOpening)
                    .help("Mark up, fill in, sign, rearrange and print this PDF (⇧⌘E)")
            }
            .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
            .panelSurface(radius: 12)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
