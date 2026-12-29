import CoreGraphics
import QuartzCore
import Testing
@testable import KeaCore

/// How an agent moves in a page you can see.
struct AgentMotionTests {
    let room = CGSize(width: 1200, height: 800)

    @Test func farAndSmallTakesLonger() {
        let near = AgentMotion.travel(distance: 80, target: 40), far = AgentMotion.travel(distance: 900, target: 40)
        #expect(near < far)
        #expect(AgentMotion.travel(distance: 900, target: 200) < far)
        #expect(far < 1.2)
        #expect(AgentMotion.travel(distance: 0, target: 40) < 0.2)
    }

    @Test func theWayStartsAndEndsWhereItShould() {
        let a = CGPoint(x: 100, y: 500), b = CGPoint(x: 900, y: 120)
        #expect(AgentMotion.way(from: a, to: b, at: 0) == a)
        #expect(AgentMotion.way(from: a, to: b, at: 1) == b)
        #expect(AgentMotion.ease(0) == 0 && AgentMotion.ease(1) == 1 && abs(AgentMotion.ease(0.5) - 0.5) < 1e-9)
    }

    @Test func aSpringArrivesAndStops() {
        var spring = AgentSpring(0, stiffness: 210, damping: 0.74)
        spring.target = 300
        for _ in 0..<240 { spring.step(1.0 / 60) }
        #expect(spring.isStill && spring.value == 300)
        // A frame that took very long does not throw it away.
        spring.target = 0
        spring.step(5)
        #expect(spring.value > -400 && spring.value < 700)
    }

    @Test func shortTextGoesLetterByLetterAndLongTextInTime() {
        #expect(AgentMotion.strokes("Porto", beat: 0.115, longest: 5) == ["P", "o", "r", "t", "o"])
        let long = String(repeating: "word ", count: 200)
        let parts = AgentMotion.strokes(long, beat: 0.115, longest: 5)
        #expect(parts.joined() == long)
        #expect(Double(parts.count) * 0.115 <= 5)
        #expect(AgentMotion.strokes("one\ntwo", beat: 0.115, longest: 5) == ["one\ntwo"])
        #expect(AgentMotion.strokes("", beat: 0.115, longest: 5).isEmpty)
        #expect(AgentMotion.strokes("👩‍👩‍👧 ok", beat: 0.115, longest: 5).first == "👩‍👩‍👧")
    }

    @Test func aFieldThatFormatsStillCounts() {
        #expect(AgentMotion.landed("5551234567", in: "(555) 123-4567"))
        #expect(AgentMotion.landed("say \"hi\"", in: "say “hi”"))
        #expect(AgentMotion.landed("a b", in: "a\u{A0}b"))
        #expect(!AgentMotion.landed("Porto", in: "Por"))
        #expect(!AgentMotion.landed("!!!", in: ""))
    }

    @Test func atHomeThePageIsUntouched() {
        let home = AgentCamera.home(room)
        let p = CGPoint(x: 317, y: 655)
        let seen = home.seen(p, in: room)
        #expect(abs(seen.x - p.x) < 1e-9 && abs(seen.y - p.y) < 1e-9)
    }

    /// The arrow is drawn over the page and the page is a layer: both must say the same place.
    @Test func arrowAndPageAgree() {
        for camera in [AgentCamera.home(room), .resting(room), .close(to: CGPoint(x: 1100, y: 90), in: room), .close(to: CGPoint(x: 60, y: 760), in: room)] {
            for p in [CGPoint(x: 0, y: 0), CGPoint(x: 1200, y: 800), CGPoint(x: 1100, y: 90), CGPoint(x: 333, y: 444)] {
                let seen = camera.seen(p, in: room)
                for upward in [false, true] {
                    let m = camera.matrix(in: room, upward: upward)
                    let x = p.x, y = upward ? room.height - p.y : p.y
                    let w = x * m.m14 + y * m.m24 + m.m44
                    let sx = (x * m.m11 + y * m.m21 + m.m41) / w, sy = (x * m.m12 + y * m.m22 + m.m42) / w
                    #expect(abs(sx - seen.x) < 0.001)
                    #expect(abs((upward ? room.height - sy : sy) - seen.y) < 0.001)
                }
            }
        }
    }

    /// Leaning in must never push the thing it is about to click out of the page's room.
    @Test func whatItClicksStaysInSight() {
        for x in stride(from: 20.0, through: 1180, by: 145) {
            for y in stride(from: 20.0, through: 780, by: 95) {
                let seen = AgentCamera.close(to: CGPoint(x: x, y: y), in: room).seen(CGPoint(x: x, y: y), in: room)
                #expect(seen.x > 15 && seen.x < 1185 && seen.y > 15 && seen.y < 785)
            }
        }
    }

    @Test func theQuestionStaysInsideThePage() {
        let size = CGSize(width: 340, height: 170), page = CGRect(x: 12, y: 12, width: 1176, height: 776)
        for target in [CGRect(x: 0, y: 0, width: 80, height: 30), CGRect(x: 1150, y: 770, width: 50, height: 30), CGRect(x: 500, y: 300, width: 120, height: 40),
                       CGRect(x: 0, y: 0, width: 1200, height: 800)] {
            #expect(page.contains(AgentMotion.card(size, by: target, in: page)))
        }
        // It does not cover the button it asks about when there is room.
        #expect(!AgentMotion.card(size, by: CGRect(x: 500, y: 300, width: 120, height: 40), in: page).intersects(CGRect(x: 500, y: 300, width: 120, height: 40)))
    }
}

@Suite struct AgentKeysAndFields {
    @Test func whatIsNoFieldIsNeverTypedInto() {
        func field(_ tag: String, _ type: String = "", role: String = "", editable: Bool = true) -> Bool {
            ElementFacts(role: role, name: "x", tag: tag, type: type, editable: editable).takesText
        }
        #expect(field("input") && field("input", "text") && field("input", "EMAIL") && field("textarea") && field("div", role: "textbox"))
        #expect(!field("button", editable: false) && !field("a", editable: false) && !field("select", editable: false) && !field("div", editable: false))
        for type in ["submit", "button", "checkbox", "radio", "file", "image", "reset", "Submit"] { #expect(!field("input", type)) }
        // A button inside a text that can be edited stays a button.
        #expect(!field("button", editable: true))
        // A button inside an editable part counts as editable to the page. It is still a button.
        for role in ["button", "link", "menuitem", "checkbox", "switch", "tab", "option"] { #expect(!field("div", role: role, editable: true), "\(role)") }
        #expect(field("div", role: "textbox", editable: true))
        #expect(!field("summary", editable: true))
    }

    @Test func typingAndKeysInsideAnEditablePartAreJudgedLikeTheClickItStartsWith() {
        // Typing starts with a click. A thing inside an editable part may be a button that does not say so.
        for action in [AgentAction.type(submit: false), .type(submit: true), .pressEnter, .pressSpace] {
            #expect(RiskRules.assess(action, on: ElementFacts(name: "Delete account", tag: "div", editable: true)) != .none)
            #expect(RiskRules.assess(action, on: ElementFacts(name: "Dear all", tag: "div", editable: true)) == .none)
        }
        #expect(RiskRules.assess(.type(submit: false), on: ElementFacts(role: "textbox", name: "Pay to", tag: "input", type: "text", editable: true)) == .none)
        #expect(RiskRules.assess(.type(submit: false), on: ElementFacts(role: "textbox", name: "Write a reply", tag: "div", editable: true)) == .none)
    }

    @Test func enterAndSpaceOnAButtonAreJudgedLikeTheClickTheyAre() {
        let buy = ElementFacts(role: "button", name: "Buy now", tag: "button")
        let roleOnly = ElementFacts(role: "button", name: "Buy now", tag: "div")
        for action in [AgentAction.pressEnter, .pressSpace] {
            #expect(RiskRules.assess(action, on: buy) == RiskRules.assess(.click, on: buy))
            #expect(RiskRules.assess(action, on: buy) != .none)
            #expect(RiskRules.assess(action, on: roleOnly) != .none)
            #expect(RiskRules.assess(action, on: ElementFacts(role: "button", name: "Next", tag: "button")) == .none)
            // What lies in another site's frame cannot be read, so you are asked.
            for tag in ["iframe", "frame", "object", "embed"] { #expect(RiskRules.assess(action, on: ElementFacts(tag: tag)) != .none, "\(tag)") }
        }
        #expect(RiskRules.assess(.pressSpace, on: ElementFacts(role: "textbox", name: "Pay to", tag: "input", type: "text", editable: true)) == .none)
        #expect(RiskRules.assess(.pressSpace, on: ElementFacts(role: "textbox", tag: "input", type: "password", editable: true)) != .none)
    }

    @Test func aNewConnectionIsAnotherCaller() {
        let one = UUID(), two = UUID()
        #expect([ToolCaller.connection("a", one): 1][.connection("a", two)] == nil)
        #expect([ToolCaller.connection("a", one): 1][.connection("a", one)] == 1)
    }
}
