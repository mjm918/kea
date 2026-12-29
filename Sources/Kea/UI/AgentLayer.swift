import AppKit
import KeaCore
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import SwiftUI
import WebKit

/// Everything Kea draws over a page an agent works in, but for the glass itself (`GlassLens`), which lies on the page.
struct AgentLayer: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let agents = app.agents
        ZStack {
            if agents.shows(in: browser) {
                AgentShade()
                AgentArrow()
                AgentLabel()
            }
            if let approval = agents.approval, agents.asksOnPage(in: browser) {
                AgentQuestion(approval: approval).id(approval.id)
                    .transition(.asymmetric(insertion: .identity, removal: .modifier(active: FoldBack(on: true), identity: FoldBack(on: false))))
            }
            if agents.session != nil, agents.inBackground, !agents.takenOver, agents.approval == nil, let tab = agents.workingTab {
                AgentPeek(tab: tab)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(theme.spring, value: agents.inBackground)
        .animation(theme.spring, value: agents.session)
        .animation(.smooth(duration: 0.24), value: agents.approval)
    }
}

/// Mail has no toolbar and no page to say what an agent does, or to ask you something. This does it over Mail.
struct AgentBesideMail: View {
    private let app = AppModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let agents = app.agents
        ZStack(alignment: .bottom) {
            Color.clear.allowsHitTesting(false)
            if let approval = agents.approval {
                ApprovalCard(approval: approval).id(approval.id).transition(.scale(scale: 0.96, anchor: .bottom).combined(with: .opacity))
            } else if agents.humanCheckHost != nil {
                YourTurnCard().transition(.scale(scale: 0.96, anchor: .bottom).combined(with: .opacity))
            } else if agents.session != nil, agents.takenOver || agents.workingTab == nil {
                TakeOverBar().transition(.move(edge: .bottom).combined(with: .opacity))
            } else if agents.session != nil, let tab = agents.workingTab {
                AgentPeek(tab: tab)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(16)
        .animation(theme.spring, value: agents.approval)
        .animation(theme.spring, value: agents.session)
        .animation(theme.spring, value: agents.takenOver)
    }
}

/// The question goes back into the button it came out of.
private struct FoldBack: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        let look = AppModel.shared.agents.glass.look
        let middle = UnitPoint(x: (look.origin.x + look.glass.midX) / max(look.size.width, 1), y: (look.origin.y + look.glass.midY) / max(look.size.height, 1))
        content.scaleEffect(on ? 0.3 : 1, anchor: middle).opacity(on ? 0 : 1).blur(radius: on ? 6 : 0)
    }
}

/// A breath of shade over the rest of the page, so the eye goes where the agent goes.
private struct AgentShade: View {
    var body: some View {
        let look = AppModel.shared.agents.glass.look
        if look.shade > 0.01 {
            Rectangle()
                .fill(RadialGradient(colors: [.black.opacity(0), .black.opacity(0.11)],
                                     center: UnitPoint(x: (look.origin.x + look.shadeAt.x) / max(look.size.width, 1), y: (look.origin.y + look.shadeAt.y) / max(look.size.height, 1)),
                                     startRadius: look.shadeSize * 1.3, endRadius: look.shadeSize * 1.3 + 640))
                .opacity(look.shade)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// The arrow's outline, tip at the top left, in a 26 × 34 box.
struct ArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 26, sy = rect.height / 34
        var path = Path()
        for (i, p) in [(3, 2), (3, 27.6), (9, 21.8), (13.2, 31.4), (17.3, 29.7), (13.2, 20.3), (21.3, 20.3)].enumerated() {
            let point = CGPoint(x: rect.minX + p.0 * sx, y: rect.minY + p.1 * sy)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// The agent's own pointer: the usual arrow, in blue glass. It floats up while it travels and goes down on a click.
private struct AgentArrow: View {
    private static let size = CGSize(width: 24, height: 31.4)
    private static let tip = UnitPoint(x: 3 / 26, y: 2 / 34)

    var body: some View {
        let look = AppModel.shared.agents.glass.look
        if look.arrowShows > 0.01 {
            let shape = ArrowShape()
            let scale = (1 + look.height * 0.16) * (1 - look.press * 0.16)
            ZStack(alignment: .topLeading) {
                shape.fill(.black.opacity(0.42 - look.height * 0.2))
                    .blur(radius: 2 + look.height * 4)
                    .offset(x: 1 + look.height * 12, y: 3 + look.height * 20)
                shape.fill(LinearGradient(stops: [.init(color: Color(.sRGB, red: 0.61, green: 0.83, blue: 1), location: 0),
                                                  .init(color: Color(.sRGB, red: 0.12, green: 0.49, blue: 1), location: 0.45),
                                                  .init(color: Color(.sRGB, red: 0.29, green: 0.34, blue: 0.91), location: 1)],
                                          startPoint: UnitPoint(x: 0.1, y: 0), endPoint: UnitPoint(x: 0.65, y: 1)))
                shape.stroke(.white, style: StrokeStyle(lineWidth: 1.9, lineJoin: .round))
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .scaleEffect(scale, anchor: Self.tip)
            .rotationEffect(.degrees(look.lean), anchor: Self.tip)
            .position(x: look.origin.x + look.arrow.x + Self.size.width * (0.5 - Self.tip.x), y: look.origin.y + look.arrow.y + Self.size.height * (0.5 - Self.tip.y))
            .opacity(look.arrowShows)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// What it is about to do, on a small white label under the glass.
private struct AgentLabel: View {
    @State private var wide: CGFloat = 0

    var body: some View {
        let look = AppModel.shared.agents.glass.look
        if look.labelShows > 0.01, !look.label.isEmpty {
            let over = look.glass.maxY + 46 > look.size.height
            let x = min(max(look.glass.midX, wide / 2 + 10), max(wide / 2 + 10, look.size.width - wide / 2 - 10))
            Text(look.label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(white: 0.1))
                .lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.22), radius: 7, y: 3)
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { wide = $0 }
                .scaleEffect(0.86 + 0.14 * look.labelShows)
                .opacity(look.labelShows)
                .position(x: look.origin.x + x, y: look.origin.y + (over ? look.glass.minY - 24 : look.glass.maxY + 24))
                .allowsHitTesting(false)
        }
    }
}

// MARK: - The question

/// A risky step, waiting for the user: the glass on the button opens into the question. Only a real click here, or a
/// finger on Touch ID, answers it.
private struct AgentQuestion: View {
    let approval: AgentGate.Approval
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var from = CGRect.zero
    @State private var origin = CGPoint.zero
    @State private var room = CGSize.zero
    @State private var tall: CGFloat = 170
    @State private var open = false
    /// For the first moment it takes no clicks: it may have opened right under your mouse.
    @State private var ready = false

    private let width: CGFloat = 350

    var body: some View {
        let page = CGRect(origin: origin, size: room).insetBy(dx: 12, dy: 12)
        let card = AgentMotion.card(CGSize(width: width, height: tall), by: from, in: page)
        let now = open ? card : from
        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: max(now.width, 1), height: max(now.height, 1))
                .panelSurface(radius: open ? 20 : min(from.height / 2, 24))
                .opacity(open ? 1 : 0.2)
                .position(x: now.midX, y: now.midY)
            words
                .frame(width: width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
                .opacity(open ? 1 : 0)
                .blur(radius: open || reduceMotion ? 0 : 8)
                .position(x: card.midX, y: card.midY)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            let look = app.agents.glass.look
            origin = look.origin
            room = look.size
            from = look.glass.offsetBy(dx: look.origin.x, dy: look.origin.y)
            app.agents.glass.open(true)
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.48, dampingFraction: 0.78)) { open = true }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(600))
            ready = !Task.isCancelled
        }
        .onDisappear { app.agents.glass.open(false) }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("\(approval.who) is asking").font(theme.font(-2, weight: .medium)).foregroundStyle(theme.ink2)
            Text(approval.title).font(theme.font(2, weight: .semibold, title: true)).foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(approval.reason).font(theme.font()).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                TouchToAllow(on: ready) { app.agents.answer(approval.id, .once) }
                Spacer(minLength: 0)
                Button("Don’t Allow") { app.agents.answer(approval.id, .deny) }.buttonStyle(BarButtonStyle())
                Button(approval.allowLabel) { app.agents.answer(approval.id, .once) }.buttonStyle(BarButtonStyle(main: true))
            }
            .padding(.top, 7)
            .allowsHitTesting(ready)
        }
        .padding(16)
    }
}

/// Apple's own Touch ID sign, inside the question. A finger that belongs to this Mac's user says yes; no window of the
/// system's comes up. Not there on a Mac without Touch ID.
private struct TouchToAllow: View {
    let on: Bool
    let allow: () -> Void
    @State private var context: LAContext?
    @Environment(\.controlActiveState) private var active
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 7) {
            if let context {
                TouchSign(context: context).frame(width: 26, height: 26)
                Text("or Touch ID").font(theme.font(-2)).foregroundStyle(theme.ink2)
            }
        }
        // Only while this window is the one in use: a finger meant for something else must not say yes here.
        .task(id: on && active != .inactive) {
            guard on, active != .inactive, Self.wanted else { return }
            let fresh = LAContext()
            guard fresh.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return }
            context = fresh
            // The sign has to be on screen before it is asked: without it the system would show a window of its own.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return fresh.invalidate() }
            let yes = await withTaskCancellationHandler {
                (try? await fresh.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "allow this step")) ?? false
            } onCancel: { fresh.invalidate() }
            if yes, !Task.isCancelled { allow() } else { context = nil }
        }
        .onDisappear { context?.invalidate() }
    }

    /// A test copy leaves the finger reader alone unless it is asked to try it.
    private static let wanted: Bool = {
        let given = ProcessInfo.processInfo.environment
        return given["KEA_UI_TEST"] != "1" || given["KEA_TEST_TOUCH"] == "1"
    }()

    private struct TouchSign: NSViewRepresentable {
        let context: LAContext
        func makeNSView(context: Context) -> LAAuthenticationView { LAAuthenticationView(context: self.context, controlSize: .small) }
        func updateNSView(_ view: LAAuthenticationView, context: Context) {}
    }
}

// MARK: - The address bar at work

/// The address in the toolbar. While an agent works in the page it says what the agent does, with Pause and Stop.
struct AddressPlace: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let live = app.agents.speaks(in: browser)
        ZStack {
            if live {
                LiveAddress().transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else if let tab = browser.tab, !tab.isStartPage || tab.pluginPage != nil {
                AddressButton().transition(.opacity)
            }
        }
        .animation(theme.spring, value: live)
    }
}

struct LiveAddress: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme

    private enum State: Equatable { case working, paused, yours, asking, ended(AgentGate.Outcome) }

    private var state: State {
        let agents = app.agents
        if agents.session == nil { return .ended(agents.outcome ?? .done) }
        if agents.takenOver { return .yours }
        if agents.approval != nil { return .asking }
        return agents.paused ? .paused : .working
    }

    private var words: String {
        let agents = app.agents
        switch state {
        case .ended(.done): return "Done"
        case .ended(.stopped): return "Stopped"
        case .yours: return "You have the page"
        case .asking: return "Waiting for your answer"
        case .paused: return "Paused"
        case .working:
            if !agents.activity.isEmpty { return agents.activity }
            let run = app.assistant.run
            return agents.sessionIsAssistant && run.state.isActive ? (run.currentActivity.isEmpty ? "Thinking" : run.currentActivity) : "Waiting for the next step"
        }
    }

    var body: some View {
        let agents = app.agents, state = state, words = words
        let host = agents.workingTab?.displayHost ?? ""
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 14)
                .opacity(0.8)
            if !host.isEmpty {
                Text(host).font(theme.font(weight: .medium)).lineLimit(1).layoutPriority(1)
            }
            Text(words)
                .font(theme.font())
                .lineLimit(1)
                .truncationMode(.tail)
                .modifier(Shimmer(on: state == .working))
                .opacity(0.72)
                .id(words)
                .transition(.asymmetric(insertion: .offset(y: 9).combined(with: .opacity), removal: .offset(y: -9).combined(with: .opacity)))
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                switch state {
                case .yours:
                    Button("Hand Back") { agents.handBack() }.buttonStyle(BarButtonStyle(main: true, small: true)).padding(.trailing, 3)
                case .paused:
                    Button { agents.goOn() } label: { Image(systemName: "play.fill") }.help("Go On").accessibilityLabel("Go On")
                case .working:
                    Button { agents.pause() } label: { Image(systemName: "pause.fill") }.help("Pause").accessibilityLabel("Pause")
                case .asking, .ended: EmptyView()
                }
                if agents.session != nil {
                    Button { agents.stopAll() } label: { Image(systemName: "stop.fill") }.help("Stop (Esc twice)").accessibilityLabel("Stop")
                }
            }
            .buttonStyle(IconButtonStyle(tint: chrome.ink.opacity(0.86), size: 26, iconSize: 11))
        }
        .padding(.leading, 12)
        .padding(.trailing, 1)
        .frame(maxWidth: 480)
        .clipped()
        .island()
        .animation(.snappy(duration: 0.28), value: words)
        .animation(.snappy(duration: 0.2), value: state)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(agents.session ?? "The agent"): \(words)")
        .help(agents.session.map { "\($0) is working here. Click or type in the page to take it over." } ?? "")
    }

    private var symbol: String {
        switch state {
        case .working: return "cursorarrow"
        case .paused: return "pause.circle.fill"
        case .yours: return "person.fill"
        case .asking: return "questionmark.circle.fill"
        case .ended(.done): return "checkmark.circle.fill"
        case .ended(.stopped): return "stop.circle.fill"
        }
    }
}

/// A soft light that runs over words while something is under way.
struct Shimmer: ViewModifier {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if on, !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { time in
                let t = time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
                content.mask {
                    LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0), .init(color: .black, location: 0.5), .init(color: .black.opacity(0.55), location: 1)],
                                   startPoint: UnitPoint(x: t * 2.4 - 1.1, y: 0.5), endPoint: UnitPoint(x: t * 2.4 - 0.3, y: 0.5))
                }
            }
        } else {
            content
        }
    }
}

// MARK: - Its page is out of sight

/// You went to another tab: the page the agent works in stays with you, small, in the corner.
private struct AgentPeek: View {
    let tab: WebTab
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var picture: NSImage?
    @State private var hovering = false

    var body: some View {
        let agents = app.agents
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            Button { browser.select(tab) } label: {
                ZStack {
                    Rectangle().fill(theme.ink.opacity(0.06))
                    if let picture { Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill) }
                }
                .frame(width: 244, height: 152, alignment: .top)
                .clipShape(shape)
                .overlay(shape.strokeBorder(theme.ink.opacity(0.1), lineWidth: 0.5))
                .brightness(hovering ? 0.04 : 0)
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Go to this page")
            .accessibilityLabel("Go to the page \(agents.session ?? "the agent") works in")
            HStack(spacing: 2) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(tab.displayHost.isEmpty ? tab.title : tab.displayHost).font(theme.font(-1, weight: .medium)).foregroundStyle(theme.ink).lineLimit(1)
                    Text(agents.paused ? "Paused" : agents.activity.isEmpty ? "Thinking" : agents.activity)
                        .font(theme.font(-2)).foregroundStyle(theme.ink2).lineLimit(1)
                }
                Spacer(minLength: 6)
                Group {
                    if agents.paused {
                        Button { agents.goOn() } label: { Image(systemName: "play.fill") }.help("Go On").accessibilityLabel("Go On")
                    } else {
                        Button { agents.pause() } label: { Image(systemName: "pause.fill") }.help("Pause").accessibilityLabel("Pause")
                    }
                    Button { agents.stopAll() } label: { Image(systemName: "stop.fill") }.help("Stop (Esc twice)").accessibilityLabel("Stop")
                }
                .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.8), size: 26, iconSize: 11))
            }
            .padding(.leading, 3)
        }
        .padding(8)
        .frame(width: 260)
        .panelSurface(radius: 16)
        .task(id: tab.id) {
            while !Task.isCancelled {
                if tab.webView.window != nil, tab.webView.bounds.width > 10 {
                    let config = WKSnapshotConfiguration()
                    config.afterScreenUpdates = false
                    config.snapshotWidth = 488
                    if let fresh = try? await tab.webView.takeSnapshot(configuration: config) { picture = fresh }
                }
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
    }
}

// MARK: - The steps in the chat

/// One step the Assistant took: what it did, with a small picture of what it clicked. A click shows it bigger.
struct StepRow: View {
    let step: AgentRun.Step
    @Environment(\.theme) private var theme
    @State private var showing = false
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let picture = step.picture.flatMap(StepPictures.image)
        Button { if picture != nil { showing.toggle() } } label: {
            HStack(spacing: 10) {
                if let picture {
                    // The middle of the picture, where the arrow is: big enough to know it again.
                    Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: 92, height: 72)
                        .frame(width: 46, height: 36)
                        .clipShape(shape)
                        .overlay(shape.strokeBorder(theme.ink.opacity(0.14), lineWidth: 0.5))
                        .brightness(hovering ? 0.05 : 0)
                } else {
                    Image(systemName: step.status == .failed ? "exclamationmark.triangle.fill" : Symbol.filled(Self.symbol(step.tool)))
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(theme.ink2.opacity(0.85))
                        .frame(width: 46, height: 18)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(step.title).font(theme.font(-1)).foregroundStyle(step.status == .running ? theme.ink : theme.ink2)
                        .lineLimit(picture == nil ? 1 : 2).multilineTextAlignment(.leading)
                        .modifier(Shimmer(on: step.status == .running))
                    if let note = step.note, step.status == .failed {
                        Text(note).font(theme.font(-2)).foregroundStyle(theme.ink2.opacity(0.8)).lineLimit(2).multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(picture != nil)
        .onHover { hovering = $0 }
        .help(picture == nil ? "" : "Show this step")
        .popover(isPresented: $showing, arrowEdge: .leading) {
            if let picture {
                VStack(alignment: .leading, spacing: 8) {
                    Image(nsImage: picture).resizable().aspectRatio(contentMode: .fit).frame(width: 322)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    Text(step.title).font(theme.font(-1)).foregroundStyle(.primary).lineLimit(3).frame(width: 322, alignment: .leading)
                }
                .padding(10)
            }
        }
    }

    private static func symbol(_ tool: String) -> String {
        switch tool {
        case "read_page": return "doc.text"
        case "find": return "magnifyingglass"
        case "screenshot": return "photo"
        case "click", "select_option": return "cursorarrow"
        case "type", "press_key": return "keyboard"
        case "scroll": return "arrow.up.and.down"
        case "navigate": return "globe"
        case "tabs_list", "tab_open", "tab_select", "tab_close": return "square.on.square"
        case "wait": return "clock"
        case "show_ui": return "square.grid.2x2"
        default: return tool.hasPrefix("mail") ? "envelope" : "puzzlepiece.extension"
        }
    }
}

/// Pictures of steps, read once.
@MainActor
private enum StepPictures {
    private static let kept = NSCache<NSData, NSImage>()

    static func image(_ data: Data) -> NSImage? {
        if let known = kept.object(forKey: data as NSData) { return known }
        guard let image = NSImage(data: data) else { return nil }
        kept.setObject(image, forKey: data as NSData)
        return image
    }
}

/// What the Assistant is at between two steps, under the last one.
struct RunLine: View {
    let run: AgentRun
    @Environment(\.theme) private var theme

    var body: some View {
        switch run.state {
        case .running where !run.currentActivity.isEmpty && !stepRuns:
            Text(run.currentActivity).font(theme.font(-1)).foregroundStyle(theme.ink).modifier(Shimmer(on: true))
        case .paused(let why):
            Text(why).font(theme.font(-1)).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        default:
            EmptyView()
        }
    }

    /// The step itself says it already.
    private var stepRuns: Bool {
        guard case .steps(_, let steps)? = run.entries.last else { return false }
        return steps.last?.status == .running
    }
}
