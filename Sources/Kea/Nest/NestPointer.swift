import AppKit
import KeaCore
import SwiftUI

/// Somebody else's pointer in a Nest: an agent's while it works there, or a person's who edits along.
struct NestPointer: Identifiable, Equatable {
    let id: String
    var words: String
    /// A person's own colour. None for an agent: it has Kea's blue glass arrow, as on a web page.
    var tint: Int?
    /// Where it is, on the table: from the middle of the page's top.
    var x = 0.0, y = 0.0
    var shows = true
}

extension NestSession {
    func point(_ pointer: NestPointer) {
        if let i = pointers.firstIndex(where: { $0.id == pointer.id }) { if pointers[i] != pointer { pointers[i] = pointer } } else { pointers.append(pointer) }
    }

    func unpoint(_ id: String) { pointers.removeAll { $0.id == id } }

    /// Where the middle of the page's top is in the room now, and how far it is zoomed: what pointers go by.
    func lookAround() {
        guard let room, room.window != nil else { return }
        let zero = room.seen(NSRect(x: room.canvas.middle, y: room.canvas.top, width: 100, height: 0), from: room.canvas)
        let now = CGRect(x: zero.minX, y: zero.minY, width: zero.width / 100, height: 0)
        if now != around { around = now }
    }

    /// An agent's pointer goes over what it just made, one thing after the other, and each comes up as it gets there.
    /// All of it is in the Nest already: this is only for the eye.
    func visit(_ ids: [String], by caller: ToolCaller, words: String) {
        visiting?.cancel()
        room?.canvas.comeUp(nil)
        guard let room, room.window != nil, !ids.isEmpty else { return }
        // Only what is new waits to be seen.
        room.canvas.comesUp = Set(ids).subtracting(doc.pieces.map(\.id)).subtracting(doc.arrows.map(\.id))
        let key = "agent:" + caller.identity
        // One agent at a time: the one before it is done here.
        pointers.removeAll { $0.id.hasPrefix("agent:") && $0.id != key }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let stops = ids.count <= 12 ? ids : ids.enumerated().filter { $0.offset % (ids.count / 12 + 1) == 0 || $0.offset == ids.count - 1 }.map(\.element)
        visiting = Task { @MainActor [weak self, weak room] in
            defer { if !Task.isCancelled { room?.canvas.comeUp(nil) } }
            if !still {
                var left = ids[...]
                for stop in stops {
                    guard let self, let canvas = room?.canvas, !Task.isCancelled else { return }
                    if let spot = canvas.spot(of: stop) {
                        point(NestPointer(id: key, words: words, x: spot.x, y: spot.y))
                        try? await Task.sleep(for: .milliseconds(150))
                    }
                    while let next = left.first {
                        left = left.dropFirst()
                        canvas.comeUp(next)
                        if next == stop { break }
                    }
                }
            } else if let self, let last = ids.last, let spot = room?.canvas.spot(of: last) {
                room?.canvas.comeUp(nil)
                point(NestPointer(id: key, words: words, x: spot.x, y: spot.y))
            }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.unpoint(key) }
        }
    }
}

extension NestCanvas {
    /// Where a pointer goes for a piece, a line or an arrow: a little inside its lower right corner.
    func spot(of id: String) -> (x: Double, y: Double)? {
        let box: NSRect
        if let piece = self.box(id) { box = piece }
        else if let line = session.text.frame(ofBlock: id) { box = convert(line, from: session.text) }
        else if let arrow = arrows.middle(of: id) { return (arrow.midX - middle, arrow.midY - top) }
        else { return nil }
        return (box.maxX - min(box.width * 0.2, 26) - middle, box.maxY - min(box.height * 0.25, 18) - top)
    }

    /// Shows one of the things that wait for the pointer, or all of them.
    func comeUp(_ id: String?) {
        let now = id.map { comesUp.contains($0) ? [$0] : [] } ?? comesUp
        guard !now.isEmpty else { return }
        comesUp.subtract(now)
        for id in now {
            guard let view = views[id], view.alphaValue < 1 else { continue }
            NSAnimationContext.runAnimationGroup { $0.duration = still ? 0 : 0.2; view.animator().alphaValue = 1 }
        }
        arrows.needsDisplay = true
    }
}

/// The pointers of others, over the table. They stay where they point while it scrolls and zooms.
struct NestPointers: View {
    let session: NestSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { place in
            ForEach(session.pointers.filter(\.shows)) { pointer in
                NestPointerView(words: pointer.words, tint: pointer.tint, room: place.size.width - session.around.minX - pointer.x * session.around.width)
                    .modifier(NestPlace(x: pointer.x, y: pointer.y, around: session.around))
                    .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.12), value: [pointer.x, pointer.y])
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: session.pointers.map(\.id))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The place on the table moves softly. Where the table itself is follows the scrolling at once.
private struct NestPlace: ViewModifier, @preconcurrency Animatable {
    var x: Double, y: Double
    let around: CGRect
    var animatableData: AnimatablePair<Double, Double> {
        get { .init(x, y) }
        set { x = newValue.first; y = newValue.second }
    }

    func body(content: Content) -> some View { content.offset(x: around.minX + x * around.width, y: around.minY + y * around.width) }
}

private struct NestPointerView: View {
    let words: String
    let tint: Int?
    /// How much room there is to its right.
    let room: Double
    @State private var wide = 0.0

    var body: some View {
        let shape = ArrowShape(), size = CGSize(width: 20, height: 26)
        VStack(alignment: .leading, spacing: 2) {
            ZStack {
                shape.fill(.black.opacity(0.4)).blur(radius: 2).offset(x: 1, y: 2.5)
                if let tint { shape.fill(Color(nsColor: NestInk.pair(tint, tint))) } else {
                    shape.fill(LinearGradient(stops: [.init(color: Color(.sRGB, red: 0.61, green: 0.83, blue: 1), location: 0),
                                                      .init(color: Color(.sRGB, red: 0.12, green: 0.49, blue: 1), location: 0.45),
                                                      .init(color: Color(.sRGB, red: 0.29, green: 0.34, blue: 0.91), location: 1)],
                                              startPoint: UnitPoint(x: 0.1, y: 0), endPoint: UnitPoint(x: 0.65, y: 1)))
                }
                shape.stroke(.white, style: StrokeStyle(lineWidth: 1.7, lineJoin: .round))
            }
            .frame(width: size.width, height: size.height)
            Text(words)
                .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                .foregroundStyle(tint == nil ? Color(white: 0.1) : .white)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(tint.map { Color(nsColor: NestInk.pair($0, $0)) } ?? .white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 5, y: 2)
                .fixedSize()
                .onGeometryChange(for: Double.self) { $0.size.width } action: { wide = $0 }
                // At the right edge the words stand on the other side.
                .offset(x: room < wide + 26 ? -wide - 4 : 15)
        }
        .fixedSize()
        // The tip is what points.
        .offset(x: -size.width * 3 / 26, y: -size.height * 2 / 34)
    }
}
