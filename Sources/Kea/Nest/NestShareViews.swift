import AppKit
import KeaCore
import SwiftUI

/// At the end of the top bar while a Nest is open: who else is here, and the way to share it. In somebody else's Nest:
/// the way to be let in, and to keep a copy.
struct NestShareTools: View {
    let id: String
    @Environment(\.chrome) private var chrome
    private let app = AppModel.shared

    var body: some View {
        if let session = app.nests.session(id) {
            let sharing = app.nests.sharing, line = sharing.lines[id]
            HStack(spacing: 8) {
                if let line, !line.people.isEmpty { NestHereNow(people: line.people) }
                if let visit = sharing.visits[id] {
                    guest(session, visit, line)
                } else if !app.isGhost(session.doc.desk) {
                    let on = sharing.shares[id].map { !$0.ended } ?? false
                    word(on ? "Shared" : "Share", on ? "person.2.fill" : "square.and.arrow.up.fill", session.shareOpen, (on ? "See who can open this Nest" : "Share this Nest with a link") + " (⌥⌘S)") { session.shareOpen.toggle() }
                        .popover(isPresented: Binding(get: { session.shareOpen }, set: { session.shareOpen = $0 }), arrowEdge: .bottom) { NestShareWindow(session: session) }
                }
            }
            .noWindowDrag()
        }
    }

    @ViewBuilder private func guest(_ session: NestSession, _ visit: NestVisit, _ line: NestLine?) -> some View {
        let ghost = app.isGhost(session.doc.desk)
        if line?.over != true, !visit.edits, !ghost {
            word(line?.waiting == true ? "Waiting for an Answer" : "Ask to Edit", "pencil", session.shareOpen, "Ask the owner of this Nest to let you change it (⌥⌘S)") { session.shareOpen.toggle() }
                .popover(isPresented: Binding(get: { session.shareOpen }, set: { session.shareOpen = $0 }), arrowEdge: .bottom) { NestAskWindow(session: session) }
        }
        if !ghost { word("Keep a Copy", "plus.square.on.square.fill", false, "Make a Nest of your own from this one") { app.nests.sharing.keepCopy(id) } }
    }

    private func word(_ title: String, _ symbol: String, _ on: Bool, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                Text(title).font(.system(size: 13, weight: .medium))
            }
            .fixedSize()
        }
        .buttonStyle(NestWordStyle(tint: chrome.ink.opacity(0.9), on: on))
        .island()
        .help(help)
    }
}

private struct NestWordStyle: ButtonStyle {
    var tint: Color
    var on: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(tint)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(tint.opacity(on || configuration.isPressed ? 0.16 : (hovering ? 0.08 : 0)), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// One person: the first letter of their name on their own colour.
struct NestPersonFace: View {
    let name: String
    let tint: Int
    var size: CGFloat = 22

    var body: some View {
        let letter = name.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() }
        Group {
            if let letter { Text(letter).font(.system(size: size * 0.46, weight: .bold, design: .rounded)) } else { Image(systemName: "person.fill").font(.system(size: size * 0.46, weight: .bold)) }
        }
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .background(Color(nsColor: NestInk.pair(tint, tint)), in: Circle())
        .accessibilityHidden(true)
    }
}

/// Those who look at the Nest now, side by side.
private struct NestHereNow: View {
    let people: [NestPerson]
    @Environment(\.chrome) private var chrome

    var body: some View {
        // Those in Kea have a name. Of the others only the number is known.
        let shown = Array(people.filter(\.inKea).prefix(4))
        HStack(spacing: -5) {
            ForEach(shown) { person in
                NestPersonFace(name: person.shown, tint: person.tint).overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5).padding(-1))
            }
            if people.count > shown.count { more(people.count - shown.count, first: shown.isEmpty) }
        }
        .padding(.horizontal, 7)
        .frame(height: 28)
        .island()
        .help(NestPeopleWords.list(people))
        .accessibilityElement()
        .accessibilityLabel("Here now: " + NestPeopleWords.list(people))
        .animation(.snappy(duration: 0.2), value: people.map(\.id))
    }

    /// Those in other browsers have no name: they are counted.
    private func more(_ count: Int, first: Bool) -> some View {
        HStack(spacing: 3) {
            if first { Image(systemName: "eye.fill").font(.system(size: 11)) }
            Text(first ? "\(count)" : "+\(count)").font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
        }
        .foregroundStyle(chrome.ink.opacity(0.85))
        .padding(.leading, first ? 0 : 10)
    }
}

enum NestPeopleWords {
    static func list(_ people: [NestPerson]) -> String {
        let names = people.filter(\.inKea).map(\.shown), others = people.count - names.count
        return (names + (others > 0 ? [others == 1 ? "1 person in another browser" : "\(others) people in other browsers"] : [])).joined(separator: ", ")
    }
}

/// The small window under Share.
struct NestShareWindow: View {
    let session: NestSession
    @Environment(\.theme) private var theme
    private let app = AppModel.shared
    @State private var asks = false
    /// Addresses the user has not decided about, right before the Nest is shared.
    @State private var risky: [(address: String, risk: NestWeb.Risk)]?

    private var sharing: NestShares { app.nests.sharing }
    private var share: NestShare? { sharing.shares[session.id].flatMap { $0.ended ? nil : $0 } }
    private var line: NestLine? { sharing.lines[session.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let risky { question(risky) } else {
                if let waiting = line?.asks, let ask = waiting.first { answer(ask, more: waiting.count - 1) }
                Text("People with the link").font(.system(size: 13, weight: .semibold)).padding(.horizontal, 2)
                VStack(spacing: 2) {
                    way("Can view", "In any browser, on any device", on: !(share?.asks ?? asks)) { choose(false) }
                    way("Can ask to edit", "In Kea. You say yes to each person first.", on: share?.asks ?? asks) { choose(true) }
                }
                if let share { people(share) }
                note
                HStack(spacing: 8) {
                    if share != nil {
                        Button("Stop Sharing") { stop() }.buttonStyle(BarButtonStyle())
                        Button { copy() } label: { Label("Copy Link", systemImage: "link").frame(maxWidth: .infinity) }.buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction)
                    } else {
                        Button { begin() } label: { Label("Share and Copy Link", systemImage: "link").frame(maxWidth: .infinity) }.buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func way(_ title: String, _ text: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).opacity(on ? 1 : 0).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    Text(text).font(.system(size: 11.5)).foregroundStyle(theme.ink.opacity(0.66))
                }
            }
            .foregroundStyle(theme.ink)
            .padding(.vertical, 6)
        }
        .buttonStyle(RowButtonStyle(selected: on))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func answer(_ ask: NestAsk, more: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                NestPersonFace(name: ask.name, tint: NestPerson.tint(ask.who), size: 26)
                Text("\(ask.name) wants to edit").font(.system(size: 13, weight: .semibold)).lineLimit(2)
            }
            Text("They opened your link in Kea and typed this name. You can take this back at any time.\(more > 0 ? " \(more) more waiting." : "")")
                .font(.system(size: 12)).foregroundStyle(theme.ink.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button("Not Now") { line?.answer(ask, false) }.buttonStyle(BarButtonStyle())
                Button("Allow") { sharing.allow(ask, in: session.id) }.buttonStyle(BarButtonStyle(main: true))
            }
        }
        .padding(11)
        .background(theme.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.bottom, 4)
    }

    @ViewBuilder private func people(_ share: NestShare) -> some View {
        if !share.editors.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Can edit").font(.system(size: 11.5)).foregroundStyle(theme.ink.opacity(0.66)).padding(.horizontal, 2)
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(share.editors) { editor in
                            HStack(spacing: 9) {
                                NestPersonFace(name: editor.name, tint: line?.people.first { $0.name == editor.name && $0.edits }?.tint ?? NestPerson.tints[7])
                                Text(editor.name).font(.system(size: 13)).lineLimit(1)
                                Spacer(minLength: 6)
                                Button("Take Back") { withAnimation(.snappy) { sharing.takeBack(editor.key, in: session.id) } }.buttonStyle(BarButtonStyle(small: true)).help("\(editor.name) can still view the Nest")
                            }
                            .frame(height: 30)
                            .padding(.horizontal, 2)
                        }
                    }
                }
                .frame(height: min(CGFloat(share.editors.count) * 32, 130))
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        if let here = line?.people, !here.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Here now").font(.system(size: 11.5)).foregroundStyle(theme.ink.opacity(0.66))
                Text(NestPeopleWords.list(here)).font(.system(size: 11.5, weight: .medium)).lineLimit(2)
            }
            .padding(.horizontal, 2)
        }
        if share.asks || !share.editors.isEmpty {
            HStack(spacing: 8) {
                Text("Your name for them").font(.system(size: 12)).foregroundStyle(theme.ink.opacity(0.75))
                TextField("Owner", text: Binding(get: { sharing.shares[session.id]?.name ?? "" }, set: { name in sharing.change(session.id) { $0.name = String(name.prefix(30)) } }))
                    .textFieldStyle(.roundedBorder).font(.system(size: 12))
            }
            .padding(.horizontal, 2)
        }
    }

    private var note: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: line?.trouble == nil || share == nil ? "lock.fill" : "exclamationmark.triangle.fill").font(.system(size: 11))
            Text(share != nil ? line?.trouble ?? Self.words : Self.words).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(theme.ink.opacity(0.7))
        .padding(.horizontal, 4)
    }

    private static let words = "Live pages stay live. Each person uses their own sign-in, never yours. Screenshots are shared as they look."

    // MARK: Before the first time

    private func question(_ risky: [(address: String, risk: NestWeb.Risk)]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(risky.count == 1 ? "One address is better kept here" : "\(risky.count) addresses are better kept here").font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(risky.prefix(5).enumerated()), id: \.offset) { _, one in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Image(systemName: one.risk == .key ? "key.fill" : "house.fill").font(.system(size: 11)).frame(width: 14)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(NestWeb.host(one.address).isEmpty ? "A file on this Mac" : NestWeb.host(one.address)).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                            Text(one.risk == .key ? "The address may let anyone in who has it." : "It opens only on this Mac or your own network.").font(.system(size: 11.5)).foregroundStyle(theme.ink.opacity(0.66))
                        }
                    }
                }
                if risky.count > 5 { Text("and \(risky.count - 5) more").font(.system(size: 11.5)).foregroundStyle(theme.ink.opacity(0.66)) }
            }
            Text("Without them, others see an empty card in their place. Yours stays as it is.").font(.system(size: 11.5)).foregroundStyle(theme.ink.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Cancel") { self.risky = nil }.buttonStyle(BarButtonStyle()).keyboardShortcut(.cancelAction)
                Spacer(minLength: 0)
                Button("Share Anyway") { go(open: risky.map(\.address)) }.buttonStyle(BarButtonStyle())
                Button("Leave Out") { go(open: []) }.buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Doing it

    private func choose(_ on: Bool) {
        guard share != nil else { asks = on; return }
        sharing.allowAsking(on, in: session.id)
    }

    private func begin() {
        var seen: Set<String> = []
        let found = NestWeb.risks(session.doc).filter { seen.insert($0.address).inserted }.map { (address: $0.address, risk: $0.risk) }
        if found.isEmpty { go(open: []) } else { risky = found }
    }

    private func go(open: [String]) {
        risky = nil
        guard sharing.start(session.id, asks: asks, open: open) != nil else { return }
        copy()
    }

    private func copy() {
        sharing.copyLink(session.id)
    }

    private func stop() {
        session.shareOpen = false
        sharing.stop(session.id)
        app.toast("The link stopped working")
    }
}

/// Under "Ask to Edit".
struct NestAskWindow: View {
    let session: NestSession
    @Environment(\.theme) private var theme
    private let app = AppModel.shared
    @State private var name = ""
    @FocusState private var typing: Bool

    var body: some View {
        let sharing = app.nests.sharing, line = sharing.lines[session.id]
        VStack(alignment: .leading, spacing: 10) {
            if line?.waiting == true {
                Text("The owner was asked").font(.system(size: 13, weight: .semibold))
                Text("They see it when their Kea is open. Leave this Nest open, and the yes arrives by itself.").font(.system(size: 12)).foregroundStyle(theme.ink.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button("Stop Asking") { line?.stopAsking(); session.shareOpen = false }.buttonStyle(BarButtonStyle()) }
            } else {
                Text("Ask to edit this Nest").font(.system(size: 13, weight: .semibold))
                TextField("Your name", text: $name).textFieldStyle(.roundedBorder).focused($typing).onSubmit(ask)
                Text("The owner and the others here see this name. Until they say yes, you can view it and use its live pages.").font(.system(size: 12)).foregroundStyle(theme.ink.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel") { session.shareOpen = false }.buttonStyle(BarButtonStyle()).keyboardShortcut(.cancelAction)
                    Button("Ask", action: ask).buttonStyle(BarButtonStyle(main: true)).keyboardShortcut(.defaultAction).disabled(NestSaying.clean(name).isEmpty)
                }
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear { name = sharing.visits[session.id]?.name.isEmpty == false ? sharing.visits[session.id]!.name : sharing.usualName; typing = true }
    }

    private func ask() {
        guard !NestSaying.clean(name).isEmpty else { return }
        app.nests.sharing.ask(session.id, name: name)
        session.shareOpen = false
        app.toast("Asked. The yes arrives here by itself.")
    }
}

/// Over a guest's Nest that did not come yet, or is over.
struct NestGuestNote: View {
    let id: String
    @Environment(\.theme) private var theme
    private let app = AppModel.shared

    var body: some View {
        if app.nests.sharing.visits[id] != nil, let line = app.nests.sharing.lines[id] {
            if line.over {
                HStack(spacing: 12) {
                    Text("This Nest is no longer shared. This is how it looked last.").font(.system(size: 13))
                    if let nest = app.nests.nest(id), !app.isGhost(nest.desk) { Button("Keep a Copy") { app.nests.sharing.keepCopy(id) }.buttonStyle(BarButtonStyle(small: true)) }
                }
                .padding(.leading, 14).padding(.trailing, app.nests.nest(id).map { app.isGhost($0.desk) } == true ? 14 : 8)
                .frame(height: 38)
                .panelSurface(radius: 12)
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            } else if !line.here {
                VStack(spacing: 8) {
                    if line.trouble == nil { ProgressView().controlSize(.small) }
                    Text(line.trouble ?? "Opening…").font(.system(size: 13)).foregroundStyle(theme.ink.opacity(0.7))
                }
                .padding(18)
                .panelSurface(radius: 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// Where the others write, and what they hold: a cursor and a line round the piece in their own colour. It lies on the
/// table, so it scrolls and zooms with it.
final class NestOthersView: NSView {
    weak var canvas: NestCanvas?
    var people: [NestPerson] = [] { didSet { if people != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let canvas else { return }
        for person in people {
            let color = NestInk.pair(person.tint, person.tint)
            if let id = person.piece, let view = canvas.views[id] {
                let box = canvas.box(id) ?? view.frame
                color.setStroke()
                let line = NSBezierPath(roundedRect: box.insetBy(dx: -2, dy: -2), xRadius: 12, yRadius: 12)
                line.lineWidth = 2
                line.stroke()
                flag(person.shown, NSPoint(x: box.minX, y: box.minY - 4), color)
            } else if let caret = person.caret, let at = canvas.session.text.caretFrame(block: caret.block, at: caret.at) {
                let rect = convert(at, from: canvas.session.text)
                color.setFill()
                NSBezierPath(roundedRect: NSRect(x: rect.minX - 1, y: rect.minY, width: 2, height: rect.height), xRadius: 1, yRadius: 1).fill()
                flag(person.shown, NSPoint(x: rect.minX - 1, y: rect.minY), color)
            }
        }
    }

    private func flag(_ name: String, _ at: NSPoint, _ color: NSColor) {
        let words = NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white])
        let size = words.size(), box = NSRect(x: at.x, y: at.y - 17, width: size.width.rounded(.up) + 12, height: 17)
        color.setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        words.draw(at: NSPoint(x: box.minX + 6, y: box.minY + (17 - size.height) / 2))
    }
}
