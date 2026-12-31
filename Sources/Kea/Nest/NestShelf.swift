import AppKit
import KeaCore
import Observation
import SwiftUI
import Vision

/// The library: Kea's stickers, shapes and ready-made pieces, and the ones you kept yourself.
@MainActor @Observable
final class NestShelf {
    /// Something you kept: a sticker cut out of a picture, or pieces you want again.
    struct Kept: Codable, Identifiable, Equatable {
        var id = Nest.newID()
        var name: String
        var pieces: [NestPiece]
        /// The ones that sit with the stickers.
        var sticker: Bool { pieces.count == 1 && pieces[0].kind == .sticker }
    }

    private(set) var kept: [Kept] = []
    @ObservationIgnored private var file: URL?
    static var shared: NestShelf { AppModel.shared.nests.shelf }

    func load(from folder: URL) {
        let file = folder.appendingPathComponent("mine", isDirectory: true).appendingPathComponent("mine.json")
        self.file = file
        guard let data = try? Data(contentsOf: file), let read = try? JSONDecoder().decode([Kept].self, from: data) else { return }
        kept = read
    }

    /// The pictures the kept things need.
    var pictures: Set<String> { Set(kept.flatMap { $0.pieces.compactMap(\.file) }) }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(kept) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    func remove(_ id: String) { kept.removeAll { $0.id == id }; save() }

    // MARK: Taking from it

    /// What a name like "sticker/star" stands for: one piece, or several lying around their middle.
    static func pieces(named name: String) -> [NestPiece] {
        let parts = name.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return [] }
        switch parts[0] {
        case "sticker": return NestArt.sticker(parts[1]) == nil ? [] : [NestPiece(.sticker, w: 96, h: 96, name: parts[1])]
        case "shape": return NestArt.shapes.first { $0.id == parts[1] }.map { [NestPiece(.shape, w: $0.w, h: $0.h, ink: 1, shadow: false, name: $0.id)] } ?? []
        case "ready":
            guard let kind = NestReady.kinds.first(where: { $0.id == parts[1] }) else { return [] }
            let size = NestReady.layout(kind.id, kind.start)
            return [NestPiece(.ready, w: size.w, h: size.h, name: kind.id, cells: kind.start)]
        case "mine": return (shared.kept.first { $0.id == parts[1] }?.pieces ?? []).map { piece in var piece = piece; piece.id = Nest.newID(); return piece }
        default: return []
        }
    }

    // MARK: Keeping something

    static func canKeep(_ piece: NestPiece) -> Bool { piece.kind != .live && piece.kind != .area }

    static func keep(_ pieces: [NestPiece], name: String? = nil) {
        guard let first = pieces.first else { return }
        // They are kept around their own middle, straight from wherever they lay.
        let boxes = pieces.map { piece -> (l: Double, t: Double, r: Double, b: Double) in
            let box = NestGeometry.box(w: piece.w, h: piece.h, scale: piece.scale, turn: piece.turn)
            return (piece.x - box.w / 2, piece.y - box.h / 2, piece.x + box.w / 2, piece.y + box.h / 2)
        }
        let x = (boxes.map(\.l).min()! + boxes.map(\.r).max()!) / 2, y = (boxes.map(\.t).min()! + boxes.map(\.b).max()!) / 2
        let own = pieces.map { piece -> NestPiece in
            var piece = piece
            piece.x -= x
            piece.y -= y
            return piece
        }
        let words = [first.text, first.title].first { !$0.isEmpty }
        let called = name ?? (pieces.count > 1 ? "\(pieces.count) pieces" : words.map { String($0.prefix(24)) } ?? NestPieceNames.kind(first))
        shared.kept.insert(Kept(name: called, pieces: own), at: 0)
        shared.save()
        AppModel.shared.toast(first.kind == .sticker && pieces.count == 1 ? "Kept with your stickers" : "Kept in the Library, under Ready-made")
    }

    // MARK: Cutting a sticker out of a picture

    /// Cuts what stands out of a picture and gives it a white edge, like a real sticker.
    static func cut(_ image: NSImage) async -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> Data? in
            let request = VNGenerateForegroundInstanceMaskRequest(), handler = VNImageRequestHandler(cgImage: cg)
            guard (try? handler.perform([request])) != nil, let found = request.results?.first, !found.allInstances.isEmpty,
                  let buffer = try? found.generateMaskedImage(ofInstances: found.allInstances, from: handler, croppedToInstancesExtent: true) else { return nil }
            let shape = CIImage(cvPixelBuffer: buffer), size = shape.extent.size, edge = max(max(size.width, size.height) * 0.022, 3)
            // The edge is the cut-out itself, grown and all white, under it.
            let white = shape.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
            let grown = white.applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": edge]).applyingFilter("CIGaussianBlur", parameters: ["inputRadius": edge * 0.12])
            let whole = shape.composited(over: grown), rect = shape.extent.insetBy(dx: -edge * 1.4, dy: -edge * 1.4)
            // A sticker needs no more than this, and a Nest is shared more easily.
            let k = min(1, 700 / max(rect.width, rect.height))
            let small = whole.cropped(to: rect).transformed(by: CGAffineTransform(scaleX: k, y: k)), context = CIContext()
            guard let out = context.createCGImage(small, from: small.extent.integral) else { return nil }
            return NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:])
        }.value
    }

    /// Cuts a sticker out and lays it on the table, and keeps it with the stickers.
    static func cutSticker(from image: NSImage?, for session: NestSession) {
        guard let image else { return AppModel.shared.toast("That is not a picture Kea can show.") }
        Task { @MainActor in
            session.working += 1
            defer { session.working -= 1 }
            guard let data = await cut(image), let known = AppModel.shared.nests.keep(data) else {
                AppModel.shared.toast("Nothing in that picture stands out enough to cut out.")
                return
            }
            let k = 150 / max(known.size.width, known.size.height)
            let piece = NestPiece(.sticker, w: known.size.width * k, h: known.size.height * k, name: "cut", file: known.name)
            session.add(piece, name: "Sticker")
            shared.kept.insert(Kept(name: "Mine", pieces: [piece]), at: 0)
            shared.save()
        }
    }

    static func chooseForSticker(_ session: NestSession) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "Cut Out"
        panel.message = "Kea cuts out what stands in front, on this Mac."
        panel.begin { answer in
            MainActor.assumeIsolated { if answer == .OK, let url = panel.url { cutSticker(from: NSImage(contentsOf: url), for: session) } }
        }
    }
}

extension NestSession {
    /// Adds a thing from the library. Several pieces keep their places to one another.
    func addFromShelf(_ name: String, at spot: (x: Double, y: Double)? = nil, slot: NestCanvas.Slot? = nil) {
        let pieces = NestShelf.pieces(named: name)
        guard let first = pieces.first else { return }
        guard pieces.count > 1 else { add(first, at: spot, slot: slot, name: first.kind == .sticker ? "Sticker" : (first.kind == .shape ? "Shape" : "Add")); return }
        let boxes = pieces.map { NestGeometry.box(w: $0.w, h: $0.h, scale: $0.scale, turn: $0.turn) }
        let wide = zip(pieces, boxes).map { abs($0.x) * 2 + $1.w }.max() ?? 200, tall = zip(pieces, boxes).map { abs($0.y) * 2 + $1.h }.max() ?? 200
        let place = spot ?? freeSpot(w: wide, h: tall)
        edit("Add") { nest in
            for var piece in pieces { piece.x += place.x; piece.y += place.y; nest.pieces.append(piece) }
        }
        room?.sync()
        picked = Set(pieces.map(\.id))
        room?.canvas.showGrips()
        refresh()
    }

    func addSheet(_ cells: [[String]]? = nil, inText: Bool = false) {
        let cells = cells ?? Array(repeating: ["", "", ""], count: 4)
        let widths = cells.contains { $0.contains { !$0.isEmpty } } ? NestSheet.widths(cells) : nil
        let size = NestSheet.size(cells, widths: widths)
        let piece = NestPiece(.sheet, w: size.w, h: size.h, scale: min(1, 520 / size.w), cells: cells, widths: widths)
        if inText { addInText(piece, name: "Sheet") } else { add(piece, name: "Sheet") }
        if widths == nil { use(piece.id) }
    }

    /// Cells copied from a spreadsheet become a sheet.
    func pasteSheet(_ text: String) -> Bool {
        guard let cells = NestSheet.read(text) else { return false }
        addSheet(cells, inText: room?.window?.firstResponder === self.text)
        return true
    }
}

// MARK: - The window

struct NestShelfWindow: View {
    let session: NestSession
    @Environment(\.theme) private var theme
    @State private var picking = NestMenuPlace()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 2) {
                part("Stickers", 0)
                part("Shapes", 1)
                part("Ready-made", 2)
            }
            .padding(2)
            .background(theme.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            ScrollView {
                switch session.shelfPart {
                case 0: stickers
                case 1: shapes
                default: ready
                }
            }
            .scrollIndicators(.never)
            .frame(maxHeight: .infinity)
            if session.shelfPart == 0 {
                Button { cutMenu() } label: { Label("Cut One Out of a Picture", systemImage: "scissors").frame(maxWidth: .infinity) }
                    .buttonStyle(BarButtonStyle())
                    .background(NestMenuMark(place: picking))
            } else if session.shelfPart == 2 {
                Text("Right-click a piece of your own and choose “Add to Library” to see it here too.")
                    .font(.system(size: 12)).foregroundStyle(theme.ink.opacity(0.7)).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
        }
        .foregroundStyle(theme.ink)
        .padding(11)
        .frame(width: 350, height: 384)
        .panelSurface(radius: 16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Library")
    }

    private func part(_ name: String, _ number: Int) -> some View {
        Button { session.shelfPart = number } label: {
            Text(name).font(.system(size: 12.5, weight: .medium)).frame(maxWidth: .infinity).frame(height: 26)
                .background { if session.shelfPart == number { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: NestInk.card)).shadow(color: .black.opacity(0.14), radius: 1.5, y: 0.5) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(session.shelfPart == number ? .isSelected : [])
    }

    private var stickers: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
            ForEach(NestShelf.shared.kept.filter(\.sticker)) { kept in
                item("mine/\(kept.id)", kept.name) {
                    if let image = AppModel.shared.nests.picture(kept.pieces[0].file) { Image(nsImage: image).resizable().scaledToFit().shadow(color: .black.opacity(0.28), radius: 1.5, y: 1).padding(8) }
                }
                .contextMenu { Button("Remove From the Library") { NestShelf.shared.remove(kept.id) } }
            }
            ForEach(NestArt.stickers) { sticker in
                item("sticker/\(sticker.id)", sticker.name) {
                    if let image = NestStickers.image(sticker.id) { Image(nsImage: image).resizable().scaledToFit().shadow(color: .black.opacity(0.28), radius: 1.5, y: 1).padding(9) }
                }
            }
        }
    }

    private var shapes: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
            ForEach(NestArt.shapes) { shape in
                item("shape/\(shape.id)", shape.name) { NestFace(pieces: NestShelf.pieces(named: "shape/\(shape.id)")).padding(14) }
            }
        }
    }

    private var ready: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2), spacing: 6) {
            ForEach(NestReady.kinds) { kind in named("ready/\(kind.id)", kind.name) }
            ForEach(NestShelf.shared.kept.filter { !$0.sticker }) { kept in
                named("mine/\(kept.id)", kept.name).contextMenu { Button("Remove From the Library") { NestShelf.shared.remove(kept.id) } }
            }
        }
    }

    private func named(_ name: String, _ words: String) -> some View {
        item(name, words, tall: 104) {
            VStack(spacing: 6) {
                NestFace(pieces: NestShelf.pieces(named: name)).frame(maxHeight: .infinity)
                Text(words).font(.system(size: 12)).lineLimit(1)
            }
            .padding(9)
        }
    }

    private func item<Face: View>(_ name: String, _ words: String, tall: CGFloat = 84, @ViewBuilder _ face: @escaping () -> Face) -> some View {
        NestShelfItem(name: name, words: words, tall: tall, add: { session.addFromShelf(name) }, face: face)
    }

    private func cutMenu() {
        let menu = NSMenu()
        menu.addItem(BlockMenuItem("Choose a File…", symbol: "folder.fill") { NestShelf.chooseForSticker(session) })
        let paste = BlockMenuItem("From the Clipboard", symbol: "doc.on.clipboard.fill") {
            let board = NSPasteboard.general
            NestShelf.cutSticker(from: (board.data(forType: .png) ?? board.data(forType: .tiff)).flatMap { NSImage(data: $0) }, for: session)
        }
        paste.check = { _ in NSPasteboard.general.availableType(from: [.png, .tiff]) != nil }
        menu.addItem(paste)
        let pictures = session.doc.pieces.filter { $0.kind == .picture }
        if !pictures.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "From a Picture in This Nest"))
            for piece in pictures.prefix(12) {
                menu.addItem(BlockMenuItem(piece.title.isEmpty ? "Picture" : String(piece.title.prefix(40))) { NestShelf.cutSticker(from: AppModel.shared.nests.picture(piece.file), for: session) })
            }
        }
        picking.open(menu)
    }
}

/// One thing in the library: a click adds it, or drag it where it should go.
private struct NestShelfItem<Face: View>: View {
    let name: String
    let words: String
    let tall: CGFloat
    let add: () -> Void
    @ViewBuilder let face: () -> Face
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: add) {
            face()
                .frame(maxWidth: .infinity).frame(height: tall)
                .background(theme.ink.opacity(hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onDrag { NSItemProvider(object: (NestDrop.newPrefix + name) as NSString) }
        .help("\(words). Click to add it, or drag it to its place.")
        .accessibilityLabel(words)
    }
}

/// Pieces drawn small, as large as there is room.
struct NestFace: View {
    let pieces: [NestPiece]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { room in
            if let image = NestPainter.picture(of: pieces, fitting: room.size, dark: scheme == .dark) {
                Image(nsImage: image).frame(width: room.size.width, height: room.size.height)
            }
        }
        .allowsHitTesting(false)
    }
}
