import AppKit
import KeaCore
import SwiftUI

/// A Nest in a tab: the room, and the small windows that float over it. One of them at a time.
struct NestStage: View {
    let id: String
    let tab: WebTab?
    var topInset: CGFloat = 0
    /// In a split view the pane has its own edges.
    var framed = true
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    private let app = AppModel.shared

    var body: some View {
        let alone = framed && browser.leftPanel == nil && browser.rightPanel == nil && app.railEntries.isEmpty
        Group {
            if app.nests.on, let session = app.nests.session(id) {
                NestDesk(session: session)
            } else {
                gone
            }
        }
        .padding(.top, topInset)
        .padding(.horizontal, alone ? 8 : 0)
        .padding(.bottom, alone ? 8 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var gone: some View {
        VStack(spacing: 10) {
            NestIcon().fill(theme.ink.opacity(0.4)).frame(width: 34, height: 34)
            Text(app.nests.on ? "This Nest is gone" : "Nest is switched off").font(theme.font(2, weight: .semibold)).foregroundStyle(theme.ink.opacity(0.75))
            Text(app.nests.on ? "It was deleted, here or on another Mac." : "Switch it on to see this page again.")
                .font(theme.font()).foregroundStyle(theme.ink.opacity(0.6))
            HStack(spacing: 8) {
                if let tab { Button("Close Tab") { browser.close(tab) }.buttonStyle(BarButtonStyle()) }
                if !app.nests.on { Button("Switch On") { app.host.setEnabled(NestPlugin.id, true) }.buttonStyle(BarButtonStyle(main: true)) }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NestDesk: View {
    let session: NestSession
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    @Environment(\.baseScheme) private var baseScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        NestRoomHost(session: session, browser: browser)
            .background(Color(nsColor: NestInk.room), in: shape)
            .overlay { floats }
            .clipShape(shape)
            .overlay(shape.strokeBorder(theme.ink.opacity(0.08), lineWidth: 0.5).allowsHitTesting(false))
            .environment(\.colorScheme, baseScheme)
    }

    private var floats: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            if let bar = session.textBar {
                NestFloat(frame: bar.frame, above: true) { NestFormatBar(session: session, bar: bar) }
                    .transition(pop(.bottom))
            }
            if let slash = session.slash {
                NestFloat(frame: slash.frame, above: false, leading: true) { NestSlashMenu(session: session, slash: slash) }
                    .transition(pop(.topLeading))
            }
        }
        .overlay {
            // One small window at a time: the one for frames takes the bar's place.
            if let mini = session.mini, session.textBar == nil, session.slash == nil, !session.drawing {
                if session.frameOpen, mini.pieces.count == 1, let piece = session.doc.piece(mini.pieces[0]) {
                    NestFloat(frame: mini.frame.insetBy(dx: -8, dy: -4), above: true, beside: true) { NestFrameWindow(session: session, piece: piece) }
                        .transition(pop(.leading))
                } else {
                    // Under a piece there is the handle that turns it: the bar leaves it free.
                    let turns = mini.pieces.count == 1 && !mini.using && !session.doc.isInText(mini.pieces[0])
                    NestFloat(frame: mini.frame, above: true, under: turns ? 42 : 10) { NestMiniBar(session: session, mini: mini) }
                        .transition(pop(.bottom))
                }
            }
        }
        .overlay { if !session.pointers.isEmpty { NestPointers(session: session) } }
        .overlay { NestGuestNote(id: session.id) }
        .overlay(alignment: .topLeading) {
            if session.shelfOpen { NestShelfWindow(session: session).padding(14).transition(pop(.topLeading)) }
        }
        .overlay(alignment: .bottom) {
            if !session.drawing, AppModel.shared.agents.approval == nil, let job = session.job, !(job.key.hasPrefix("assistant:") && browser.isOpen(Builtins.assistantPanel)) {
                NestJobBar(session: session, job: job).transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            if session.drawing { NestDrawBar(session: session).transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: session.shelfOpen)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: session.drawing)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: session.job == nil)
        .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: session.frameOpen)
        .animation(reduceMotion ? nil : .snappy(duration: 0.14), value: session.mini == nil)
        .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: session.textBar == nil)
        .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: session.slash == nil)
    }

    private func pop(_ from: UnitPoint) -> AnyTransition { reduceMotion ? .opacity : .scale(scale: 0.96, anchor: from).combined(with: .opacity) }
}

/// Puts a small window beside a place in the room, and keeps it inside the room's edges.
struct NestFloat<Content: View>: View {
    let frame: CGRect
    /// Over the place, or under it. It changes sides when there is no room.
    var above: Bool
    /// Starts where the place starts, not in its middle.
    var leading = false
    /// To the right of the place, or to its left.
    var beside = false
    /// How far it keeps when it is under the place.
    var under: CGFloat = 10
    @ViewBuilder var content: () -> Content
    @State private var size = CGSize.zero

    var body: some View {
        GeometryReader { room in
            let gap: CGFloat = 10, edge: CGFloat = 8
            let fitsRight = frame.maxX + gap + size.width <= room.size.width - edge
            let x = beside ? (fitsRight ? frame.maxX + gap : frame.minX - gap - size.width) : leading ? frame.minX - 10 : frame.midX - size.width / 2
            let over = frame.minY - gap - size.height, under = frame.maxY + (above ? self.under : 6)
            let fitsOver = over >= edge, fitsUnder = under + size.height <= room.size.height - edge
            let y = beside ? frame.midY - size.height / 2 : above ? (fitsOver ? over : (fitsUnder ? under : edge)) : (fitsUnder || !fitsOver ? under : over)
            content()
                .fixedSize()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                .offset(x: min(max(x, edge), max(room.size.width - size.width - edge, edge)), y: min(max(y, edge), max(room.size.height - size.height - edge, edge)))
                .opacity(size == .zero ? 0 : 1)
        }
    }
}

/// The bar over picked words. Each button says its key, and what to type to get the same.
struct NestFormatBar: View {
    let session: NestSession
    let bar: NestSession.TextBar
    @Environment(\.theme) private var theme
    @State private var address = ""

    var body: some View {
        HStack(spacing: 2) {
            Menu {
                let kinds: [(String, NestBlock.Kind, String)] = [("Body", .text, "0"), ("Big Heading", .heading, "1"), ("Heading", .section, "2"), ("Small Heading", .small, "3")]
                ForEach(kinds, id: \.1) { name, kind, key in
                    Toggle(name, isOn: Binding(get: { bar.kind == kind }, set: { _ in session.text.setKind(kind) }))
                        .keyboardShortcut(KeyEquivalent(Character(key)), modifiers: [.command, .option])
                }
                Divider()
                Toggle("List", isOn: Binding(get: { bar.kind == .bullet }, set: { _ in session.text.setKind(.bullet) })).keyboardShortcut("7", modifiers: [.command, .option])
                Toggle("Numbered List", isOn: Binding(get: { bar.kind == .number }, set: { _ in session.text.setKind(.number) })).keyboardShortcut("8", modifiers: [.command, .option])
                Toggle("Quote", isOn: Binding(get: { bar.kind == .quote }, set: { _ in session.text.setKind(.quote) }))
                Toggle("Code", isOn: Binding(get: { bar.kind == .code }, set: { _ in session.text.setKind(.code) }))
            } label: {
                HStack(spacing: 6) {
                    Text(Self.name(bar.kind)).font(.system(size: 13, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.7)
                }
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .disabled(bar.kind == .title)
            .accessibilityLabel("Kind of line")

            tool("Bold", "⌘B", "**two stars** around them", on: bar.style.contains(.bold)) { session.text.toggle(.bold) } label: { Text("B").font(.system(size: 14, weight: .bold)) }
            tool("Italic", "⌘I", "*one star* around them", on: bar.style.contains(.italic)) { session.text.toggle(.italic) } label: { Text("I").font(.system(size: 14.5, weight: .medium, design: .serif)).italic() }
            tool("Strike through", "⇧⌘X", "~~two waves~~ around them", on: bar.style.contains(.strike)) { session.text.toggle(.strike) } label: { Text("S").font(.system(size: 14, weight: .medium)).strikethrough() }
            tool("Highlight", "⇧⌘H", "==two equal signs== around them", on: bar.style.contains(.highlight)) { session.text.toggle(.highlight) } label: {
                Text("A").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(red: 0.11, green: 0.11, blue: 0.12)).frame(width: 18, height: 18)
                    .background(Color(red: 1, green: 0.88, blue: 0.45), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            tool("Code", "⌘E", "`back ticks` around them", on: bar.style.contains(.code)) { session.text.toggle(.code) } label: { Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 11.5, weight: .semibold)) }
            tool("Link", "⇧⌘K", "[words](address)", on: bar.link != nil) { session.linkOpen = true } label: { Image(systemName: "link").font(.system(size: 13, weight: .semibold)) }
                .popover(isPresented: Binding(get: { session.linkOpen }, set: { session.linkOpen = $0; if !$0 { session.refresh() } }), arrowEdge: .bottom) { linkCard }
            tool("To-do", "⇧⌘L", "[] and a space at the start of a line", on: bar.kind == .todo) { session.text.setKind(bar.kind == .todo ? .text : .todo) } label: {
                Image(systemName: "checkmark.square.fill").font(.system(size: 13, weight: .semibold))
            }
            .disabled(bar.kind == .title)
        }
        .padding(4)
        .panelSurface(radius: 13)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Format")
    }

    static func name(_ kind: NestBlock.Kind) -> String {
        switch kind {
        case .title: "Title"
        case .heading: "Big Heading"
        case .section: "Heading"
        case .small: "Small Heading"
        case .bullet: "List"
        case .number: "Numbered List"
        case .todo: "To-Do"
        case .quote: "Quote"
        case .code: "Code"
        default: "Body"
        }
    }

    private func tool<Label: View>(_ name: String, _ key: String, _ typed: String, on: Bool, action: @escaping () -> Void, @ViewBuilder label: @escaping () -> Label) -> some View {
        NestBarButton(name: name, key: key, typed: typed, on: on, action: action, label: label)
    }

    private var linkCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(bar.link == nil ? "Add a Link" : "Change the Link").font(.system(size: 13, weight: .semibold))
            TextField("Web address", text: $address)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .onSubmit { link(address) }
            HStack {
                if bar.link != nil { Button("Remove Link") { link(nil) }.buttonStyle(BarButtonStyle()) }
                Spacer()
                Button("Cancel") { session.linkOpen = false }.buttonStyle(BarButtonStyle()).keyboardShortcut(.cancelAction)
                Button(bar.link == nil ? "Add Link" : "Change Link") { link(address) }
                    .buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction)
                    .disabled(NestMarkdown.web(address) == nil)
            }
        }
        .padding(14)
        .onAppear { address = bar.link ?? "" }
    }

    private func link(_ text: String?) {
        if let text {
            guard let good = NestMarkdown.web(text) else { return }
            session.text.setLink(good)
        } else { session.text.setLink(nil) }
        session.linkOpen = false
        session.room?.window?.makeFirstResponder(session.text)
        session.refresh()
    }
}

/// A button of a bar that floats in a Nest, with a tip: its name and key, and how to type it.
struct NestBarButton<Label: View>: View {
    let name: String
    var key = ""
    var typed: String?
    var on = false
    /// False for a button that has its words on it.
    var tips = true
    let action: () -> Void
    @ViewBuilder var label: () -> Label
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false
    @State private var tip = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Button(action: action) {
            label()
                .foregroundStyle(theme.ink)
                .frame(minWidth: 34, minHeight: 30)
                .background(theme.ink.opacity(on ? 0.15 : (hovering ? 0.08 : 0)), in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .onHover { inside in
            hovering = inside
            if !inside { tip = false }
        }
        .task(id: hovering) {
            guard hovering, tips else { return }
            try? await Task.sleep(for: .milliseconds(450))
            if !Task.isCancelled { tip = true }
        }
        .overlay(alignment: .top) {
            if tip || forced { NestTip(name: name, key: key, typed: typed).fixedSize().offset(y: -58).transition(.opacity).allowsHitTesting(false) }
        }
        .zIndex(tip ? 1 : 0)
        .animation(.easeOut(duration: 0.12), value: tip)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var forced: Bool {
        #if DEBUG
        NestDebug.tip == name
        #else
        false
        #endif
    }
}

/// What a button does, its key, and the way to type it. Dark on every look, so it reads over any page.
struct NestTip: View {
    let name: String
    let key: String
    var typed: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 14) {
                Text(name).font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                Text(key).font(.system(size: 12)).opacity(0.75)
            }
            if let typed { Text("or type \(typed)").font(.system(size: 12)).opacity(0.85) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 11)
        .frame(height: typed == nil ? 28 : 46)
        .background(Color(red: 0.15, green: 0.155, blue: 0.175), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
    }
}
