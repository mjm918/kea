import Foundation
import Testing
@testable import KeaCore

@Suite struct JSONTests {
    @Test func roundTrip() throws {
        let v = try JSONValue.parse(#"{"a":1,"b":[true,null,"x",2.5],"c":{"d":"é/"}}"#)
        #expect(v["a"]?.intValue == 1)
        #expect(v["b"]?[0]?.boolValue == true)
        #expect(v["b"]?[1] == .null)
        #expect(v["b"]?[3]?.doubleValue == 2.5)
        #expect(v.serialized() == #"{"a":1,"b":[true,null,"x",2.5],"c":{"d":"é/"}}"#)
    }
}

@Suite struct LookTests {
    @Test func contrastMaths() {
        let white = RGB(css: "#FFFFFF")!, black = RGB(css: "#000")!
        #expect(abs(white.contrast(with: black) - 21) < 0.01)
        #expect(RGB(css: "rgb(28, 58, 70)")?.hex == "#1C3A46")
        #expect(RGB(css: "#1C3A46")!.prefersLightText)
        #expect(!RGB(css: "#EFE8DA")!.prefersLightText)
    }

    @Test func paperLookPasses() {
        var look = Look(id: "x.paper", name: "Paper", scheme: "light")
        look.colors = .init(ground: "#EFE8DA", panel: "#F7F2E7", raised: "#FFFDF8", ink: "#2A2622", ink2: "#6B6257", accent: "#2B4C7E", line: "#D9CFBC")
        #expect(LookCheck.problems(in: look).isEmpty)
        #expect(LookCheck.shapeProblems(in: look).isEmpty)
    }

    @Test func oddValuesAreRefused() {
        var look = Look(id: "x.odd", name: "Odd")
        look.layout.tabs = "floor"
        look.layout.assistant = "left"
        look.type.size = 40
        look.colors.ink = "blurple"
        #expect(LookCheck.shapeProblems(in: look).count == 4)
    }

    @Test func lookFileWithMissingPartsUsesDefaults() throws {
        let look = try JSONDecoder().decode(Look.self, from: Data(##"{"id":"x.min","colors":{"accent":"#FF0000"},"layout":{"tabs":"top"}}"##.utf8))
        #expect(look.name == "x.min")
        #expect(look.colors.toolbar == "site")
        #expect(look.layout.tabs == "top")
        #expect(look.layout.sidebar == "left")
        #expect(look.type.size == 13)
    }
}

@Suite struct RiskTests {
    @Test func plainStepsRunAlone() {
        #expect(RiskRules.assess(.click, on: ElementFacts(role: "link", name: "Pricing", tag: "a")) == .none)
        #expect(RiskRules.assess(.type(submit: false), on: ElementFacts(role: "textbox", name: "Title", tag: "input", type: "text")) == .none)
        #expect(RiskRules.assess(.click, on: ElementFacts(role: "button", name: "Next", tag: "button")) == .none)
        #expect(RiskRules.assess(.click, on: ElementFacts(role: "tab", name: "Postage", tag: "button")) == .none, "\"post\" inside another word is not a match")
    }

    @Test func riskyStepsWait() {
        for name in ["Buy now", "Place order", "Publish 6 listings", "Delete account", "Send", "Pay RM 68.00", "Sign up", "Allow"] {
            let risk = RiskRules.assess(.click, on: ElementFacts(role: "button", name: name, tag: "button"))
            guard case .needsUser = risk else { Issue.record("\(name) should wait for the user"); continue }
        }
    }

    @Test func searchIsNotRisky() {
        let search = ElementFacts(role: "button", name: "Submit", tag: "button", type: "submit", formSubmitName: "Submit", formIsSearch: true, submitsForm: true)
        #expect(RiskRules.assess(.click, on: search) == .none)
        #expect(RiskRules.assess(.pressEnter, on: ElementFacts(role: "searchbox", name: "Search", tag: "input", type: "search", formIsSearch: true)) == .none)
    }

    @Test func signInAndPaymentFormsWait() {
        let login = ElementFacts(role: "button", name: "Continue", tag: "button", type: "submit", formSubmitName: "Continue", formHasPassword: true, submitsForm: true)
        #expect(RiskRules.assess(.click, on: login) == .needsUser("This sends a sign-in form."))
        let field = ElementFacts(role: "textbox", name: "Email", tag: "input", type: "email", formSubmitName: "Continue", formHasPassword: true)
        #expect(RiskRules.assess(.pressEnter, on: field) == .needsUser("This sends a sign-in form."))
        let pay = ElementFacts(role: "textbox", name: "Name on card", tag: "input", type: "text", formSubmitName: "Continue", formHasPayment: true)
        #expect(RiskRules.assess(.type(submit: true), on: pay) == .needsUser("This sends payment details."))
    }

    @Test func secretsAreNeverTyped() {
        for facts in [ElementFacts(tag: "input", type: "password"), ElementFacts(tag: "input", type: "text", autocomplete: "cc-number"),
                      ElementFacts(tag: "input", type: "text", autocomplete: "one-time-code")] {
            guard case .userOnly = RiskRules.assess(.type(submit: false), on: facts) else { Issue.record("secret field typed"); continue }
        }
    }
}

@Suite struct BotCheckTests {
    @Test func wallsAndWidgets() {
        #expect(BotCheckDetector.detect(PageFacts(title: "Just a moment...", bodyText: "Verifying you are human. This may take a few seconds.",
                                                  visibleFrames: ["https://challenges.cloudflare.com/cdn-cgi/x"])) == .wall("Cloudflare"))
        #expect(BotCheckDetector.detect(PageFacts(title: "Sign in", bodyText: String(repeating: "word ", count: 600),
                                                  visibleFrames: ["https://www.google.com/recaptcha/api2/anchor?k=x"])) == .widget("reCAPTCHA"))
        #expect(BotCheckDetector.detect(PageFacts(title: "Shop", bodyText: "Our systems have detected unusual traffic from your computer network.")) == .wall("this site"))
    }

    @Test func normalPagesAreNotChecks() {
        #expect(BotCheckDetector.detect(PageFacts(title: "Inkwell Market", bodyText: String(repeating: "Prints and frames. ", count: 200),
                                                  visibleFrames: ["https://www.youtube.com/embed/x"])) == .none)
        // A long article that only talks about robots is not a wall.
        #expect(BotCheckDetector.detect(PageFacts(title: "Are you a robot? An essay", bodyText: String(repeating: "essay text ", count: 400))) == .none)
    }
}

@Suite struct FilterTests {
    @Test func hostRule() {
        let r = FilterConverter.convert("||doubleclick.net^")
        #expect(r.rules.count == 1)
        #expect(r.rules[0]["trigger"]?["url-filter"]?.stringValue == #"^[^:]+:(//)?([^/]+\.)?doubleclick\.net[^a-zA-Z0-9_.%-]"#)
        #expect(r.rules[0]["action"]?["type"]?.stringValue == "block")
        #expect(r.rules[0]["trigger"]?["resource-type"]?.arrayValue?.contains("document") == false, "never blocks the page itself")
        #expect(r.blockedHosts == ["doubleclick.net"])
    }

    @Test func optionsAndExceptions() {
        let r = FilterConverter.convert("""
        ! comment
        [Adblock Plus 2.0]
        ||ads.example.com^$third-party,script
        /banner/*/img^$domain=news.example|blog.example
        @@||good.example.com^$script
        ||tracker.example^$csp=script-src
        ##.ad-banner
        news.example,~sub.news.example##.sidebar-ad
        blog.example##.promo
        example.org#?#div:-abp-has(.x)
        """)
        #expect(r.rules.count == 5)
        #expect(r.skipped == 3)
        let first = r.rules[0]["trigger"]!
        #expect(first["load-type"] == ["third-party"])
        #expect(first["resource-type"] == ["script"])
        #expect(r.rules[1]["trigger"]?["if-domain"] == ["*news.example", "*blog.example"])
        #expect(r.rules[1]["trigger"]?["url-filter"]?.stringValue == "/banner/.*/img[^a-zA-Z0-9_.%-]")
        #expect(r.groups[1].rules.map { $0["action"]?["selector"]?.stringValue } == [".ad-banner"])
        #expect(r.groups[2].rules.map { $0["trigger"]?["if-domain"] } == [["*blog.example"]])
        #expect(r.groups[0].rules.count == 2)
        #expect(r.groups[0].exceptions.map { $0["action"]?["type"]?.stringValue } == ["ignore-previous-rules"])
    }

    /// YouTube's Skip button sits in `.video-ads`. EasyList hides that everywhere but there.
    @Test func hidingLeavesNamedSitesAlone() {
        let r = FilterConverter.convert("""
        ##.video-ads
        ###ad-top
        ads.google.com,youtube.com#@#.video-ads
        techymedies.com#@##ad-top
        ~shop.example##.promo
        blog.example#@#.promo
        news.example,blog.example##.sidebar
        blog.example#@#.sidebar
        ##.gone
        #@#.gone
        """)
        #expect(r.skipped == 1, "a selector kept on every site is no rule at all")
        let (generic, named) = (r.groups[1].rules, r.groups[2].rules)
        #expect(generic.map { $0["action"]?["selector"]?.stringValue } == [".video-ads", "#ad-top", ".promo"])
        #expect(generic[0]["trigger"]?["unless-domain"] == ["*ads.google.com", "*youtube.com"])
        #expect(generic[1]["trigger"]?["unless-domain"] == ["*techymedies.com"])
        #expect(generic[2]["trigger"]?["unless-domain"] == ["*shop.example", "*blog.example"])
        #expect(named.count == 1)
        #expect(named[0]["trigger"]?["if-domain"] == ["*news.example"])
    }

    @Test func pagesWithoutGenericHiding() {
        let r = FilterConverter.convert("""
        ##.ad
        site.example##.ad2
        @@||www.youtube.com^$generichide
        @@$generichide,domain=a.example|b.example
        @@||clean.example^$elemhide
        @@||odd.example^$generichide,script
        """)
        #expect(r.skipped == 1)
        let youtube = #"^[^:]+:(//)?([^/]+\.)?www\.youtube\.com[^a-zA-Z0-9_.%-]"#
        let generic = r.groups[1].exceptions
        #expect(generic.count == 12, "a page in a tab, a page in a frame, and what that frame loads, for four sites")
        #expect(generic[0] == ["trigger": ["url-filter": ".*", "if-top-url": [.string(youtube)]], "action": ["type": "ignore-previous-rules"]])
        #expect(generic[1]["trigger"] == ["url-filter": .string(youtube), "resource-type": ["document"]])
        #expect(generic[2]["trigger"]?["if-frame-url"] == [.string(youtube)])
        // Rules for named sites stay, unless the list says to hide nothing at all there.
        #expect(r.groups[2].exceptions.count == 3)
        #expect(r.groups[2].exceptions[0]["trigger"]?["if-top-url"]?.arrayValue?.first?.stringValue?.contains("clean") == true)
        #expect(r.groups[0].exceptions.isEmpty)
    }

    /// A page the list leaves alone as a whole keeps what the hiding rules would take from it too.
    @Test func wholePageExceptionsAlsoLiftHiding() {
        let r = FilterConverter.convert("##.ad\nsite.example##.ad2\n||ads.example^\n@@||calm.example^$document\n@@||cdn.example^$script")
        #expect(r.groups[0].exceptions.count == 2)
        for hiding in r.groups[1...] {
            #expect(hiding.exceptions.count == 1)
            #expect(hiding.exceptions[0]["trigger"]?["url-filter"]?.stringValue?.contains("calm") == true)
        }
    }

    /// WebKit weighs each list on its own: an exception in another list would do nothing.
    @Test func everyPartKeepsItsExceptions() {
        let blocks = (0..<25).map { "||ads\($0).example^" }.joined(separator: "\n")
        let hides = (0..<12).map { "##.ad-\($0)" }.joined(separator: "\n")
        let parts = FilterConverter.convert(blocks + "\n" + hides + "\n@@||good.example^$script\n@@||www.youtube.com^$generichide").parts(of: 10)
        #expect(parts.map(\.rules.count) == [10, 10, 5, 10, 2])
        #expect(parts.map(\.exceptions.count) == [1, 1, 1, 3, 3])
    }

    @Test func starterListConverts() throws {
        let r = FilterConverter.convert(FilterConverter.starterList)
        #expect(r.skipped == 0)
        #expect(r.rules.count > 40)
        // The output must be JSON WebKit can read.
        _ = try JSONSerialization.jsonObject(with: Data(JSONValue.array(r.rules).serialized().utf8))
    }
}

@Suite struct SchemaTests {
    @Test func checksShape() {
        let schema = ToolSpec.schema(["ref": ["type": "string"], "times": ["type": "integer"], "mode": ["type": "string", "enum": ["a", "b"]]], required: ["ref"])
        #expect(SchemaCheck.problems(in: ["ref": "e1", "times": 2, "mode": "a"], schema: schema).isEmpty)
        #expect(SchemaCheck.problems(in: ["times": 2], schema: schema) == ["input.ref is missing"])
        #expect(SchemaCheck.problems(in: ["ref": 5], schema: schema) == ["input.ref must be text"])
        #expect(SchemaCheck.problems(in: ["ref": "e1", "mode": "z"], schema: schema).count == 1)
        #expect(SchemaCheck.problems(in: ["ref": "e1", "extra": 1], schema: schema) == ["input.extra is not a known field"])
        #expect(SchemaCheck.problems(in: "text", schema: schema) == ["input must be an object"])
    }
}

@Suite struct SitePaletteTests {
    let white = RGB(r: 1, g: 1, b: 1), black = RGB(r: 0, g: 0, b: 0)
    let blue = RGB(css: "#007AFF")!

    @Test func readsWhatThePageReports() throws {
        let report: JSONValue = ["bar": "rgb(28,58,70)", "page": "rgb(243,241,236)", "accent": "",
                                 "buttons": ["rgb(28,58,70)", "rgb(232,93,4)", "rgb(232,93,4)"],
                                 "links": ["rgb(255,255,255)"]]
        let palette = try #require(SitePalette(report: report, stated: nil))
        #expect(palette.bar.hex == "#1C3A46")
        #expect(palette.page.hex == "#F3F1EC")
        #expect(palette.accent?.hex == "#E85D04")
    }

    @Test func takesTheSitesMainButtonWithItsText() throws {
        let report: JSONValue = ["bar": "rgb(255,255,255)", "page": "rgb(255,255,255)", "buttons": [], "links": [],
                                 "buttonPairs": ["rgb(246,248,250)|rgb(36,41,47)", "rgb(246,248,250)|rgb(36,41,47)", "rgb(246,248,250)|rgb(36,41,47)",
                                                 "rgb(31,136,61)|rgb(255,255,255)"]]
        let palette = try #require(SitePalette(report: report, stated: nil))
        // The one coloured button wins over many light grey ones, and keeps its own white text.
        #expect(palette.button?.hex == "#1F883D")
        #expect(palette.buttonInk?.hex == "#FFFFFF")
        let plain = SitePalette.pickButton([(RGB(css: "#111111")!, RGB(css: "#151515")!)], on: white)
        #expect(plain?.fill.hex == "#111111")
        #expect(plain?.ink == nil)
    }

    @Test func theSitesStatedColourWinsForTheBar() throws {
        let report: JSONValue = ["bar": "rgb(255,255,255)", "page": "rgb(255,255,255)", "buttons": [], "links": []]
        let palette = try #require(SitePalette(report: report, stated: RGB(css: "#2B2440")))
        #expect(palette.bar.hex == "#2B2440")
        #expect(palette.page.hex == "#FFFFFF")
        #expect(SitePalette(report: ["bar": "rgb(1,2,3)"], stated: nil) == nil)
    }

    @Test func accentPassesOverGreysAndUnstyledLinks() {
        let grey = RGB(css: "#777777")!, plain = RGB(css: "#0000EE")!, green = RGB(css: "#1DB954")!
        #expect(SitePalette.pickAccent(stated: nil, buttons: [grey, black], links: [plain], on: white) == nil)
        #expect(SitePalette.pickAccent(stated: nil, buttons: [grey], links: [plain, green], on: black) == green)
        // The colour the site states comes first. Buttons come before links. The most used one wins.
        #expect(SitePalette.pickAccent(stated: blue, buttons: [green], links: [], on: white) == blue)
        let red = RGB(css: "#D00000")!
        #expect(SitePalette.pickAccent(stated: nil, buttons: [green, red, red], links: [blue], on: white) == red)
    }

    @Test func accentMustShowOnTheBar() {
        let navy = RGB(css: "#0A3D91")!
        #expect(SitePalette.pickAccent(stated: nil, buttons: [navy], links: [], on: RGB(css: "#0B2A5B")!) == nil)
        // No colour of its own: the Mac's accent when it shows, else plain white or black.
        #expect(SitePalette(bar: white, page: white).accent(usual: blue) == blue)
        #expect(SitePalette(bar: RGB(css: "#0A84FF")!, page: white).accent(usual: blue) == black)
        #expect(SitePalette(bar: RGB(css: "#1E4FD8")!, page: white).accent(usual: blue) == white)
    }

    @Test func cardsLiftALittleOnDarkSites() {
        let dark = SitePalette(bar: RGB(css: "#101418")!, page: white)
        #expect(dark.surface.luminance > dark.bar.luminance)
        #expect(SitePalette(bar: white, page: white).surface == white)
    }
}

@Suite struct BrandColorTests {
    typealias P = BrandColor.Pixel
    let clear = P(r: 0, g: 0, b: 0, a: 0)

    @Test func takesTheOneStrongColourOfAnIcon() throws {
        // Reddit-like: an orange circle with a white face, on a clear square.
        let orange = P(r: 1, g: 0.27, b: 0, a: 1), white = P(r: 1, g: 1, b: 1, a: 1)
        let pixels = Array(repeating: orange, count: 60) + Array(repeating: white, count: 25) + Array(repeating: clear, count: 40)
        let brand = try #require(BrandColor.pick(pixels))
        #expect(brand.hex == "#FF4500")
    }

    @Test func blackAndWhiteIconsHaveNone() {
        let black = P(r: 0.05, g: 0.05, b: 0.06, a: 1), white = P(r: 1, g: 1, b: 1, a: 1)
        #expect(BrandColor.pick(Array(repeating: black, count: 50) + Array(repeating: white, count: 50)) == nil)
    }

    @Test func manyColoursHaveNone() {
        // Google-like: four colours, none ahead.
        let colours = [P(r: 0.26, g: 0.52, b: 0.96, a: 1), P(r: 0.92, g: 0.26, b: 0.21, a: 1),
                       P(r: 0.98, g: 0.74, b: 0.02, a: 1), P(r: 0.2, g: 0.66, b: 0.33, a: 1)]
        #expect(BrandColor.pick(colours.flatMap { Array(repeating: $0, count: 25) }) == nil)
    }

    @Test func aBitOfColourIsNotABrand() {
        let black = P(r: 0, g: 0, b: 0, a: 1), red = P(r: 1, g: 0, b: 0, a: 1)
        #expect(BrandColor.pick(Array(repeating: black, count: 95) + Array(repeating: red, count: 5)) == nil)
    }

    @Test func theWindowKeepsTheColourButWhiteTextReads() {
        let ground = RGB(r: 1, g: 0.27, b: 0).windowGround
        #expect(ground.lightText)
        #expect(ground.fill.contrast(with: RGB(r: 1, g: 1, b: 1)) >= 4.5)
        #expect(ground.fill.r > ground.fill.g && ground.fill.g > ground.fill.b)
        let yellow = RGB(r: 1, g: 0.85, b: 0.1).windowGround
        #expect(!yellow.lightText)
        #expect(yellow.fill.hex == RGB(r: 1, g: 0.85, b: 0.1).hex)
    }
}

@Suite struct HistoryCompletionTests {
    func store() throws -> HistoryStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kea-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try HistoryStore(path: dir.appendingPathComponent("History.sqlite"))
    }

    @Test func completesTheSiteVisitedMost() throws {
        let h = try store()
        let base = Date().addingTimeInterval(-7200)
        for i in 0..<3 { h.record(url: "https://www.reddit.com/r/swift/\(i)", title: "Swift \(i)", desk: "Start", time: base.addingTimeInterval(Double(i) * 700)) }
        h.record(url: "https://www.reddit.com/", title: "Reddit - The heart of the internet", desk: "Start", time: base.addingTimeInterval(3000))
        h.record(url: "https://redis.io/docs", title: "Redis", desk: "Start", time: base.addingTimeInterval(4000))
        let found = h.completions(for: "red")
        #expect(found.first?.address == "reddit.com")
        #expect(found.first?.url == "https://www.reddit.com/")
        #expect(found.first?.title == "Reddit - The heart of the internet")
        #expect(found.map(\.address).contains("redis.io"))
        #expect(h.completions(for: "www.red").first?.address == "reddit.com")
    }

    @Test func keepsThePortAndCompletesWholeAddresses() throws {
        let h = try store()
        h.record(url: "http://localhost:8777/dev.html", title: "Dev", desk: "Start")
        #expect(h.completions(for: "local").first?.address == "localhost:8777")
        #expect(h.completions(for: "local").first?.url == "http://localhost:8777/")
        h.record(url: "https://github.com/apple/swift", title: "Swift", desk: "Start", time: Date().addingTimeInterval(700))
        #expect(h.completions(for: "github.com/ap").first?.address == "github.com/apple/swift")
        #expect(h.completions(for: "zzz").isEmpty)
        #expect(h.completions(for: "two words").isEmpty)
    }
}

