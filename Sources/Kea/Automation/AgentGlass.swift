import AppKit
import KeaCore
import Observation
import QuartzCore
import WebKit

/// Shows an agent at work in the page: an arrow that travels, a drop of glass that settles on what it is about to click,
/// a ring that closes before the click, and a page that leans in and back again.
///
/// It only shows. What is clicked, and whether it may be, is decided elsewhere. Everything here is measured in the
/// page's view, from its top left, before the lean.
@MainActor @Observable
final class AgentGlass {
    /// Something on the page the agent goes to.
    struct Spot: Equatable {
        /// Where it is, in the web view.
        var box: CGRect
        var radius: Double
        /// Where the arrow's tip ends and the click lands, in the web view.
        var tip: CGPoint
        /// The same place in the page's own points, for the click itself.
        var point: CGPoint
    }

    /// What Kea draws over the page this moment, as seen (after the lean).
    struct Look: Equatable {
        var arrow = CGPoint.zero
        var arrowShows = 0.0
        var height = 0.0
        var lean = 0.0
        var press = 0.0
        /// The glass as seen: the label and the question sit by it.
        var glass = CGRect.zero
        var label = ""
        var labelShows = 0.0
        var shade = 0.0
        var shadeAt = CGPoint.zero
        var shadeSize = 120.0
        /// The page's own place, inside the area Kea draws over.
        var origin = CGPoint.zero
        var size = CGSize.zero
    }

    /// The user stopped it, or took the page.
    struct Stopped: Error {}

    private(set) var look = Look()
    /// The page is held away from its usual place: a click on it now would land on something else.
    private(set) var away = false

    @ObservationIgnored weak var gate: AgentGate?
    @ObservationIgnored private weak var stand: PageStand?
    @ObservationIgnored private weak var web: WKWebView?
    @ObservationIgnored private var clock: CADisplayLink?
    @ObservationIgnored private var lastTick = 0.0

    // Where the page is held.
    @ObservationIgnored private var anchorX = AgentSpring(0)
    @ObservationIgnored private var anchorY = AgentSpring(0)
    @ObservationIgnored private var placeX = AgentSpring(0)
    @ObservationIgnored private var placeY = AgentSpring(0)
    @ObservationIgnored private var zoom = AgentSpring(1)
    @ObservationIgnored private var tiltX = AgentSpring(0, stiffness: 60)
    @ObservationIgnored private var tiltY = AgentSpring(0, stiffness: 60)
    @ObservationIgnored private var shade = AgentSpring(0)
    @ObservationIgnored private var shadeX = AgentSpring(0)
    @ObservationIgnored private var shadeY = AgentSpring(0)
    @ObservationIgnored private var shadeSize = AgentSpring(120)
    // The glass: its middle, its size, how round it is, how high it floats, how much of it there is.
    @ObservationIgnored private var x = AgentSpring(0, stiffness: 210, damping: 0.74)
    @ObservationIgnored private var y = AgentSpring(0, stiffness: 210, damping: 0.74)
    @ObservationIgnored private var w = AgentSpring(0, stiffness: 190, damping: 0.62)
    @ObservationIgnored private var h = AgentSpring(0, stiffness: 190, damping: 0.62)
    @ObservationIgnored private var radius = AgentSpring(25, stiffness: 190, damping: 0.8)
    @ObservationIgnored private var lift = AgentSpring(26, stiffness: 260, damping: 0.6)
    @ObservationIgnored private var strength = AgentSpring(0, stiffness: 240, damping: 1)
    @ObservationIgnored private var labelShows = AgentSpring(0, stiffness: 200, damping: 1)
    @ObservationIgnored private var arrowShows = AgentSpring(0, stiffness: 260, damping: 1)
    @ObservationIgnored private var pressed = AgentSpring(0, stiffness: 900, damping: 0.8)

    private struct Flight { var from: CGPoint; var to: CGPoint; var began: Double; var takes: Double; var land: () -> Void; var landed = false }
    @ObservationIgnored private var flight: Flight?
    @ObservationIgnored private var arrow = CGPoint.zero
    @ObservationIgnored private var placed = false
    @ObservationIgnored private var arrowHeight = 0.0
    @ObservationIgnored private var lean = 0.0
    /// The drop runs along with the arrow.
    @ObservationIgnored private var following = false
    @ObservationIgnored private var ring: (began: Double, takes: Double)?
    @ObservationIgnored private var ringShows = 0.0
    @ObservationIgnored private var scan: (began: Double, takes: Double)?
    @ObservationIgnored private var wave: (at: CGPoint, began: Double)?
    @ObservationIgnored private var label = ""
    @ObservationIgnored private var focus: (point: CGPoint, size: Double, part: Double)?
    /// It has clicked or typed here: the page is held a step back. Only reading leaves the page as it is.
    @ObservationIgnored private var engaged = false
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var relaxing: Task<Void, Never>?
    @ObservationIgnored private var gone: Task<Void, Never>?

    // A clock that stands still while the agent is paused.
    @ObservationIgnored private var spent = 0.0
    @ObservationIgnored private var since: Double? = CACurrentMediaTime()
    private var now: Double { spent + (since.map { CACurrentMediaTime() - $0 } ?? 0) }

    private var pace: Double { (AgentPace(rawValue: AppModel.shared.settings.agentPace) ?? .calm).rate }
    /// Reduce Motion is on: nothing flies, leans or runs out in waves. `testStill` stands in for the Mac's setting in tests.
    var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || testStill }
    @ObservationIgnored var testStill = false

    // MARK: Time

    func freeze(_ on: Bool) {
        if on, let since { spent += CACurrentMediaTime() - since; self.since = nil } else if !on, since == nil { since = CACurrentMediaTime() }
    }

    /// Throws once the user has the page or has stopped the agent. Asked again and again while it moves, so a stop
    /// is a stop, also a moment before the click.
    func check(_ token: Int) throws {
        guard let gate, gate.holds(token), !gate.takenOver, !Task.isCancelled else { throw Stopped() }
    }

    /// Paused: whatever was found out before may be old by the time it goes on.
    var isHeld: Bool { since == nil }

    /// Right before an act: waits as long as it is paused, and throws when it is over.
    func hold(_ token: Int) async throws { try await wait(0, token) }

    /// Waits in the agent's own time: a pause makes it longer.
    func wait(_ seconds: Double, _ token: Int) async throws {
        let end = now + seconds / pace
        while true {
            try check(token)
            let left = end - now
            guard left > 0 || since == nil else { return }
            try? await Task.sleep(for: .seconds(min(max(left, 0.004), 0.025)))
        }
    }

    // MARK: Where it is

    /// The page this tab shows, if it is on screen. Nil: it works out of sight, with nothing to show.
    private func onScreen(_ tab: WebTab) -> PageStand? {
        guard tab.showsWebPage else { return nil }
        return PageStand.all.allObjects.first { $0.shows(tab) }
    }

    func canShow(_ tab: WebTab) -> Bool { onScreen(tab) != nil }

    /// Gets ready to draw over this tab's page.
    @discardableResult
    private func enter(_ tab: WebTab) -> Bool {
        gone?.cancel()
        guard let next = onScreen(tab) else { drop(); return false }
        if next !== stand || tab.webView !== web {
            if next !== stand { drop() }
            next.lens.forget()
            stand = next
            web = tab.webView
            home(now: true)
        }
        if clock == nil {
            let link = next.displayLink(target: Beat(self), selector: #selector(Beat.beat(_:)))
            link.add(to: .main, forMode: .common)
            clock = link
            lastTick = 0
        }
        if !placed {
            placed = true
            arrow = CGPoint(x: size.width * 0.62, y: size.height * 0.66)
            x.snap(to: arrow.x + 9)
            y.snap(to: arrow.y + 13)
            w.snap(to: 30); h.snap(to: 30); radius.snap(to: 25)
        }
        return true
    }

    private var size: CGSize { stand?.bounds.size ?? .zero }

    /// The clock must not keep the glass alive.
    private final class Beat: NSObject {
        weak var glass: AgentGlass?
        init(_ glass: AgentGlass) { self.glass = glass }
        @MainActor @objc func beat(_ link: CADisplayLink) {
            guard let glass else { return link.invalidate() }
            let start = CACurrentMediaTime(), gap = glass.lastTick == 0 ? 0 : start - glass.lastTick
            glass.tick()
            glass.beats.append((gap, CACurrentMediaTime() - start))
            if glass.beats.count > 240 { glass.beats.removeFirst(120) }
        }
    }
    /// For tests: the time between the last frames, and what each took.
    @ObservationIgnored private var beats: [(gap: Double, work: Double)] = []

    // MARK: What the agent does

    /// A step begins: it stops reading. The page may scroll next, and the glass must not lie on what was there.
    func set() {
        relaxing?.cancel(); relaxing = nil
        guard reading != nil else { return }
        reading?.cancel(); reading = nil
        guard stand != nil else { return }
        scan = nil
        arrow = CGPoint(x: x.value, y: y.value)
        lean = 0
        arrowShows.target = 1
        bead()
    }

    /// Travels to something on the page and settles the glass on it.
    func go(to spot: Spot, in tab: WebTab, _ token: Int) async throws {
        reading?.cancel(); reading = nil
        relaxing?.cancel(); relaxing = nil
        guard enter(tab) else { return try await wait(0.35, token) }
        engaged = true
        label = ""
        labelShows.target = 0
        ringShows = 0
        ring = nil
        scan = nil
        arrowShows.target = 1
        let from = arrow
        let far = hypot(spot.tip.x - from.x, spot.tip.y - from.y)
        // Already there (a second step on the same thing): it does not fly off and back.
        let near = far < 6 && !following && strength.target == 1
        if !near {
            // Out of nothing it comes up as a drop by the arrow, not as what is left of its last shape and place.
            if strength.value < 0.05 { x.snap(to: from.x + 9); y.snap(to: from.y + 13); w.snap(to: 34); h.snap(to: 34); radius.snap(to: 17) }
            bead()
        }
        if focus == nil { rest() }
        let takes = still ? 0.12 : AgentMotion.travel(distance: far, target: min(spot.box.width, spot.box.height)) / pace
        flight = Flight(from: from, to: spot.tip, began: now, takes: takes) { [weak self] in self?.settle(on: spot) }
        tick()
        try await wait(takes * pace, token)
        // The clock of a hidden window does not beat: what it would have done is done here.
        if let left = flight { arrow = left.to; if !left.landed { left.land() } }
        flight = nil
        lean = 0
        arrowHeight = 0.3
        arrow = spot.tip
    }

    /// The thing moved while the agent was on its way to it.
    func follow(to spot: Spot) {
        guard stand != nil else { return }
        settle(on: spot)
        arrow = spot.tip
    }

    /// Says what comes next, and closes the ring round it.
    func announce(_ text: String, in tab: WebTab, _ token: Int) async throws {
        guard canShow(tab), stand != nil else { return try await wait(0.25, token) }
        label = text
        labelShows.target = 1
        ringShows = 1
        ring = (now, 0.56 / pace)
        try await wait(0.56, token)
    }

    /// The arrow goes down. The click itself comes right after.
    func down(_ token: Int) async throws {
        guard stand != nil else { return try await hold(token) }
        lift.target = 5
        w.target -= 9
        h.target -= 7
        pressed.target = 1
        try await wait(0.105, token)
    }

    /// The click has landed: a wave runs out from it and the page dips.
    func up() {
        guard stand != nil else { return }
        lift.target = 26
        w.target += 9
        h.target += 7
        pressed.target = 0
        ringShows = 0
        labelShows.target = 0
        guard !still, size.width > 1, size.height > 1 else { return }
        wave = (arrow, now)
        tiltX.speed += (arrow.y - size.height / 2) / (size.height / 2) * -34
        tiltY.speed += (arrow.x - size.width / 2) / (size.width / 2) * 40
        zoom.speed -= 0.26 * zoom.value
    }

    /// The step is done: the glass draws together again and the page moves back.
    func ease(after seconds: Double = 0.3) {
        guard stand != nil else { return }
        relaxing?.cancel()
        relaxing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.bead()
            self.rest()
        }
    }

    /// Slides down the page, part by part, while the agent reads it. Takes no time from the agent: it goes on by itself
    /// until the next step.
    func read(_ rows: [CGRect], in tab: WebTab) {
        reading?.cancel()
        // You may have taken the page, or stopped it all, while it was read.
        guard !rows.isEmpty, !still, let gate, (try? check(gate.turn)) != nil, enter(tab) else { return }
        relaxing?.cancel()
        let token = gate.turn
        reading = Task { [weak self] in
            do {
                try await self?.slide(over: rows, token)
                self?.reading = nil
            } catch {}
        }
    }

    private func slide(over rows: [CGRect], _ token: Int) async throws {
        label = ""
        labelShows.target = 0
        ringShows = 0
        if engaged { rest() }
        arrowShows.target = 0
        for (index, row) in rows.enumerated() {
            following = false
            strength.target = 1
            place(row.insetBy(dx: -9, dy: 0), radius: 14, pad: 7)
            lift.target = 22
            if index == 0 { w.value = min(w.value, 40); h.value = min(h.value, 40) }
            try await wait(0.26, token)
            scan = (now, 0.43 / pace)
            try await wait(0.43, token)
            scan = nil
            try await wait(0.05, token)
        }
        if let last = rows.last { arrow = CGPoint(x: last.minX + last.width * 0.62, y: last.midY) }
        if engaged { arrowShows.target = 1; bead() } else { fade() }
    }

    /// The glass has opened into Kea's question: it leaves its place to the card.
    func open(_ on: Bool) { strength.target = on ? 0 : 1 }

    /// The page goes back to its usual place at once, and the glass is gone.
    func leave() {
        reading?.cancel(); reading = nil
        relaxing?.cancel(); relaxing = nil
        flight = nil
        engaged = false
        focus = nil
        gone?.cancel()
        // Its place on screen was made anew meanwhile (a split view, for one): there is nothing to move back.
        guard stand != nil else { return drop() }
        fade()
        home(now: still)
        gone = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            self?.drop()
        }
    }

    /// The page it works in is going out of sight: nothing of this may stay over the next one.
    func outOfSight() { drop() }

    /// The place itself left the window (a split view makes a new one), and the frame clock went with it. Without this
    /// nothing would say that the page is back in its usual place.
    func placeWent(_ gone: PageStand) { if gone === stand || stand == nil && away { drop() } }

    private func fade() {
        following = false
        strength.target = 0
        w.target *= 0.7
        h.target *= 0.7
        arrowShows.target = 0
        labelShows.target = 0
        ringShows = 0
        scan = nil
    }

    /// Everything off, now.
    private func drop() {
        clock?.invalidate()
        clock = nil
        stand?.hold(nil)
        stand?.lens.rest()
        stand = nil
        web = nil
        placed = false
        flight = nil
        wave = nil
        engaged = false
        focus = nil
        strength.snap(to: 0); arrowShows.snap(to: 0); labelShows.snap(to: 0); shade.snap(to: 0); pressed.snap(to: 0)
        if away { away = false }
        if look != Look() { look = Look() }
    }

    // MARK: Places

    private func bead() {
        following = true
        strength.target = 1
        w.target = 50
        h.target = 50
        radius.target = 25
        lift.target = 34
        pressed.target = 0
        labelShows.target = 0
        ringShows = 0
    }

    private func settle(on spot: Spot) {
        following = false
        strength.target = 1
        place(spot.box, radius: spot.radius, pad: 11)
        lift.target = 26
        focus = (CGPoint(x: spot.box.midX, y: spot.box.midY), max(spot.box.width / 2, 70), 1)
        aim()
    }

    private func place(_ box: CGRect, radius corner: Double, pad: Double) {
        x.target = box.midX
        y.target = box.midY
        w.target = max(34, box.width + pad * 2)
        h.target = max(34, box.height + pad * 2)
        radius.target = min(corner + pad, h.target / 2)
    }

    /// The page a step back.
    private func rest() { focus = nil; aim() }

    private func aim() {
        // In a split view the pages stay as they are: there is another one right beside it.
        guard engaged, !still, stand?.standsAlone == true else { return home(now: false) }
        let full = size
        var camera = AgentCamera.resting(full)
        if let focus { camera = .close(to: focus.point, in: full) }
        anchorX.target = camera.anchor.x; anchorY.target = camera.anchor.y
        placeX.target = camera.place.x; placeY.target = camera.place.y
        zoom.target = camera.zoom; tiltX.target = camera.tiltX; tiltY.target = camera.tiltY
        shade.target = focus?.part ?? 0
        if let focus { shadeX.target = focus.point.x; shadeY.target = focus.point.y; shadeSize.target = focus.size }
    }

    private func home(now: Bool) {
        let camera = AgentCamera.home(size)
        anchorX.target = camera.anchor.x; anchorY.target = camera.anchor.y
        placeX.target = camera.place.x; placeY.target = camera.place.y
        zoom.target = 1; tiltX.target = 0; tiltY.target = 0; shade.target = 0
        guard now else { return }
        anchorX.snap(); anchorY.snap(); placeX.snap(); placeY.snap(); zoom.snap(); tiltX.snap(); tiltY.snap(); shade.snap()
    }

    private var camera: AgentCamera {
        AgentCamera(anchor: CGPoint(x: anchorX.value, y: anchorY.value), place: CGPoint(x: placeX.value, y: placeY.value),
                    zoom: zoom.value, tiltX: tiltX.value, tiltY: tiltY.value)
    }

    private var isHome: Bool { zoom.isStill && zoom.value == 1 && tiltX.isStill && tiltY.isStill && tiltX.value == 0 && tiltY.value == 0 }

    // MARK: One frame

    private func tick() {
        guard let stand, stand.window != nil else { return }
        // Another tab, Mail or an error took the page's place.
        guard let web, web.isDescendant(of: stand.page), !stand.page.isHidden else { return drop() }
        let real = CACurrentMediaTime()
        let passed = lastTick == 0 ? 1.0 / 60 : min(real - lastTick, 0.1)
        lastTick = real
        guard since != nil || gate?.takenOver == true else { return }
        // The page changed its size: what "home" is changed with it.
        if focus == nil, abs(anchorX.target - size.width / 2) > 0.5 || abs(anchorY.target - size.height / 2) > 0.5 {
            let wasHome = isHome
            aim()
            if wasHome { anchorX.snap(); anchorY.snap(); placeX.snap(); placeY.snap() }
        }
        let time = passed * (engaged ? pace.squareRoot() : 1)

        if var going = flight {
            let e = AgentMotion.ease(going.takes > 0 ? (now - going.began) / going.takes : 1)
            let next = still ? going.to : AgentMotion.way(from: going.from, to: going.to, at: e)
            lean += (min(max((next.x - arrow.x) * 1.4, -18), 18) - lean) * 0.2
            arrow = next
            arrowHeight = 0.3 + 0.7 * sin(.pi * e)
            if e > 0.62, !going.landed { going.landed = true; flight = going; going.land() }
        }
        if following { x.target = arrow.x + 9; y.target = arrow.y + 13 }
        if still { x.snap(); y.snap(); w.snap(); h.snap(); radius.snap() }

        anchorX.step(time); anchorY.step(time); placeX.step(time); placeY.step(time)
        zoom.step(time); tiltX.step(time); tiltY.step(time)
        shade.step(time); shadeX.step(time); shadeY.step(time); shadeSize.step(time)
        x.step(time); y.step(time); w.step(time); h.step(time); radius.step(time); lift.step(time)
        strength.step(time); labelShows.step(time); arrowShows.step(time); pressed.step(time)

        // The page.
        let camera = camera, full = size
        let held = !isHome
        stand.hold(held ? camera.matrix(in: full, upward: !stand.isFlipped) : nil, round: min(1, max(0, (1 - zoom.value) / 0.08 + shade.value)))
        // Nearly home counts as home: a click then lands where you see it, and is yours.
        let far = held && (abs(zoom.value - 1) > 0.006 || abs(tiltX.value) > 0.3 || abs(tiltY.value) > 0.3)
        if away != far { away = far }

        // The glass. While it runs along it stretches with its speed.
        let sx = following ? min(46, abs(x.speed) * 0.028) : 0, sy = following ? min(46, abs(y.speed) * 0.028) : 0
        let wide = max(8, w.value + sx - sy * 0.25), tall = max(8, h.value + sy - sx * 0.25)
        let box = CGRect(x: x.value - wide / 2, y: y.value - tall / 2, width: wide, height: tall)
        var drop = GlassLens.Drop(box: box, radius: min(max(4, radius.value), min(wide, tall) / 2), strength: min(max(strength.value, 0), 1), height: max(2, lift.value))
        if let ring { drop.ring = min(1, max(0, (now - ring.began) / ring.takes)); drop.ringStrength = ringShows }
        if let scan { drop.scan = min(1, max(0, (now - scan.began) / scan.takes)) }
        if let wave {
            drop.wave = wave.at
            drop.waveTime = (now - wave.began) / 0.82
            if drop.waveTime >= 1 { self.wave = nil }
        }
        stand.lens.draw(drop, over: web, now: real)

        // What Kea draws on top.
        var next = Look()
        next.arrow = camera.seen(arrow, in: full)
        next.arrowShows = min(max(arrowShows.value, 0), 1)
        next.height = arrowHeight
        next.lean = lean
        next.press = pressed.value
        next.glass = camera.seen(box, in: full)
        next.label = label
        next.labelShows = min(max(labelShows.value, 0), 1)
        next.shade = min(max(shade.value, 0), 1)
        next.shadeAt = camera.seen(CGPoint(x: shadeX.value, y: shadeY.value), in: full)
        next.shadeSize = shadeSize.value
        next.origin = stand.placeInArea
        next.size = full
        if next != look { look = next }
    }

    // MARK: For checking a test build

    var report: String {
        let s = stand?.lens.stats
        let gaps = beats.map(\.gap).sorted(), works = beats.map(\.work).sorted()
        func ms(_ list: [Double], _ part: Double) -> String { list.isEmpty ? "-" : String(format: "%.1f", list[min(list.count - 1, Int(Double(list.count) * part))] * 1000) }
        let beat = "gap=\(ms(gaps, 0.5))/\(ms(gaps, 0.95))/\(ms(gaps, 1)) work=\(ms(works, 0.5))/\(ms(works, 0.95))/\(ms(works, 1)) waited=\(String(format: "%.1f", (s?.waited ?? 0) * 1000))"
        return "on=\(stand != nil) away=\(away) zoom=\(String(format: "%.3f", zoom.value)) tilt=\(String(format: "%.1f,%.1f", tiltX.value, tiltY.value)) arrow=\(Int(arrow.x)),\(Int(arrow.y)) glass=\(Int(x.value)),\(Int(y.value)) \(Int(w.value))x\(Int(h.value)) strength=\(String(format: "%.2f", strength.value)) reading=\(reading != nil) shader=\(GlassShader.ready != nil) pictures=\(s?.pictures ?? 0) slowest=\(Int((s?.slowest ?? 0) * 1000))ms frames=\(s?.frames ?? 0) \(beat)"
    }
}
