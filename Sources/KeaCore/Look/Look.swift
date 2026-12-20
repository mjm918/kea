import Foundation

/// A Look changes how the whole app is drawn: colours, type, corners, glass, motion
/// and where things sit. It is plain data, so it works the same on every device.
public struct Look: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// "auto", "light" or "dark".
    public var scheme: String
    public var colors: Colors
    public var type: TypeSet
    public var corners: Corners
    public var glass: Glass
    public var motion: Motion
    public var layout: Layout

    public struct Colors: Codable, Equatable, Sendable {
        /// Window ground behind everything. Hex, like "#EFE8DA". Empty = system.
        public var ground: String
        /// Floating panels (sidebar, Assistant). Empty = system glass.
        public var panel: String
        /// Raised parts inside a panel (cards, fields).
        public var raised: String
        /// Main text.
        public var ink: String
        /// Second-level text.
        public var ink2: String
        /// The one accent colour. Empty = system blue.
        public var accent: String
        /// Thin lines.
        public var line: String
        /// "site" takes the colour of the open site. A hex value pins it.
        public var toolbar: String

        public init(ground: String = "", panel: String = "", raised: String = "", ink: String = "",
                    ink2: String = "", accent: String = "", line: String = "", toolbar: String = "site") {
            self.ground = ground; self.panel = panel; self.raised = raised; self.ink = ink
            self.ink2 = ink2; self.accent = accent; self.line = line; self.toolbar = toolbar
        }
    }

    public struct TypeSet: Codable, Equatable, Sendable {
        /// "system", "serif", "mono", "rounded", or the name of an installed font.
        public var body: String
        public var title: String
        /// Body size in points. The Mac default is 13.
        public var size: Double
        public init(body: String = "system", title: String = "system", size: Double = 13) {
            self.body = body; self.title = title; self.size = size
        }
    }

    public struct Corners: Codable, Equatable, Sendable {
        public var panel: Double
        public var control: Double
        public init(panel: Double = 16, control: Double = 8) { self.panel = panel; self.control = control }
    }

    public struct Glass: Codable, Equatable, Sendable {
        public var enabled: Bool
        public init(enabled: Bool = true) { self.enabled = enabled }
    }

    public struct Motion: Codable, Equatable, Sendable {
        /// Spring settle time in seconds.
        public var response: Double
        /// 1 = no bounce.
        public var damping: Double
        public init(response: Double = 0.36, damping: Double = 0.86) { self.response = response; self.damping = damping }
    }

    public struct Layout: Codable, Equatable, Sendable {
        /// "sidebar" or "top".
        public var tabs: String
        /// "left" or "right".
        public var sidebar: String
        /// "left" or "right".
        public var assistant: String
        public init(tabs: String = "sidebar", sidebar: String = "left", assistant: String = "right") {
            self.tabs = tabs; self.sidebar = sidebar; self.assistant = assistant
        }
    }

    public init(id: String, name: String, scheme: String = "auto", colors: Colors = .init(), type: TypeSet = .init(),
                corners: Corners = .init(), glass: Glass = .init(), motion: Motion = .init(), layout: Layout = .init()) {
        self.id = id; self.name = name; self.scheme = scheme; self.colors = colors; self.type = type
        self.corners = corners; self.glass = glass; self.motion = motion; self.layout = layout
    }

    // Every part is optional in a look file. Missing parts fall back to the Apple look.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        scheme = try c.decodeIfPresent(String.self, forKey: .scheme) ?? "auto"
        colors = try c.decodeIfPresent(Colors.self, forKey: .colors) ?? .init()
        type = try c.decodeIfPresent(TypeSet.self, forKey: .type) ?? .init()
        corners = try c.decodeIfPresent(Corners.self, forKey: .corners) ?? .init()
        glass = try c.decodeIfPresent(Glass.self, forKey: .glass) ?? .init()
        motion = try c.decodeIfPresent(Motion.self, forKey: .motion) ?? .init()
        layout = try c.decodeIfPresent(Layout.self, forKey: .layout) ?? .init()
    }

    /// The default: Apple's own look. Glass panels, system type, system blue, site-coloured toolbar.
    public static let glass = Look(id: "kea.look.glass", name: "Glass")
}

extension Look.Colors {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            ground: try c.decodeIfPresent(String.self, forKey: .ground) ?? "",
            panel: try c.decodeIfPresent(String.self, forKey: .panel) ?? "",
            raised: try c.decodeIfPresent(String.self, forKey: .raised) ?? "",
            ink: try c.decodeIfPresent(String.self, forKey: .ink) ?? "",
            ink2: try c.decodeIfPresent(String.self, forKey: .ink2) ?? "",
            accent: try c.decodeIfPresent(String.self, forKey: .accent) ?? "",
            line: try c.decodeIfPresent(String.self, forKey: .line) ?? "",
            toolbar: try c.decodeIfPresent(String.self, forKey: .toolbar) ?? "site")
    }
}

extension Look.TypeSet {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(body: try c.decodeIfPresent(String.self, forKey: .body) ?? "system",
                  title: try c.decodeIfPresent(String.self, forKey: .title) ?? "system",
                  size: try c.decodeIfPresent(Double.self, forKey: .size) ?? 13)
    }
}

extension Look.Corners {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(panel: try c.decodeIfPresent(Double.self, forKey: .panel) ?? 16,
                  control: try c.decodeIfPresent(Double.self, forKey: .control) ?? 8)
    }
}

extension Look.Glass {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true)
    }
}

extension Look.Motion {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(response: try c.decodeIfPresent(Double.self, forKey: .response) ?? 0.36,
                  damping: try c.decodeIfPresent(Double.self, forKey: .damping) ?? 0.86)
    }
}

extension Look.Layout {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(tabs: try c.decodeIfPresent(String.self, forKey: .tabs) ?? "sidebar",
                  sidebar: try c.decodeIfPresent(String.self, forKey: .sidebar) ?? "left",
                  assistant: try c.decodeIfPresent(String.self, forKey: .assistant) ?? "right")
    }
}

// MARK: - Colour maths

/// An sRGB colour, 0...1 per channel.
public struct RGB: Equatable, Sendable {
    public var r: Double, g: Double, b: Double

    public init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }

    /// Reads "#RGB", "#RRGGBB", "rgb(r, g, b)" and "rgba(r, g, b, a)".
    public init?(css: String) {
        let text = css.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasPrefix("#") {
            var hex = String(text.dropFirst())
            if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6 || hex.count == 8, let value = UInt64(hex.prefix(6), radix: 16) else { return nil }
            self.init(r: Double((value >> 16) & 0xFF) / 255, g: Double((value >> 8) & 0xFF) / 255, b: Double(value & 0xFF) / 255)
            return
        }
        if text.hasPrefix("rgb") {
            let inside = text.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
            let parts = inside.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).compactMap { Double($0) }
            guard parts.count >= 3 else { return nil }
            self.init(r: parts[0] / 255, g: parts[1] / 255, b: parts[2] / 255)
            return
        }
        return nil
    }

    public var hex: String {
        func part(_ v: Double) -> String { String(format: "%02X", Int((min(max(v, 0), 1) * 255).rounded())) }
        return "#" + part(r) + part(g) + part(b)
    }

    /// WCAG relative luminance.
    public var luminance: Double {
        func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// WCAG contrast ratio, 1...21.
    public func contrast(with other: RGB) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// True when white text reads better on this colour than black text.
    public var prefersLightText: Bool { contrast(with: RGB(r: 1, g: 1, b: 1)) >= contrast(with: RGB(r: 0, g: 0, b: 0)) }
}

public struct LookProblem: Equatable, Sendable {
    public var what: String
    public var ratio: Double
    public var needed: Double
    public var text: String { "\(what): contrast \(String(format: "%.1f", ratio)), needs \(String(format: "%.1f", needed))" }
}

public enum LookCheck {
    /// Body text needs 4.5:1 (WCAG AA). Second-level text and the accent need 3:1.
    public static func problems(in look: Look) -> [LookProblem] {
        var out: [LookProblem] = []
        let c = look.colors
        func check(_ what: String, _ fg: String, _ bg: String, _ needed: Double) {
            guard let f = RGB(css: fg), let b = RGB(css: bg) else { return }
            let ratio = f.contrast(with: b)
            if ratio < needed { out.append(LookProblem(what: what, ratio: ratio, needed: needed)) }
        }
        check("Text on the window", c.ink, c.ground, 4.5)
        check("Text on panels", c.ink, c.panel, 4.5)
        check("Text on cards", c.ink, c.raised, 4.5)
        check("Small text on the window", c.ink2, c.ground, 3)
        check("Small text on panels", c.ink2, c.panel, 3)
        check("Accent on the window", c.accent, c.ground, 3)
        check("Accent on panels", c.accent, c.panel, 3)
        if RGB(css: c.toolbar) != nil, c.toolbar != "site" {
            // Toolbar text is black or white, whichever reads better, so only very mid tones fail.
            let bar = RGB(css: c.toolbar)!
            let best = max(bar.contrast(with: RGB(r: 1, g: 1, b: 1)), bar.contrast(with: RGB(r: 0, g: 0, b: 0)))
            if best < 4.5 { out.append(LookProblem(what: "Text on the toolbar", ratio: best, needed: 4.5)) }
        }
        return out
    }

    /// Unknown values are refused so a look file cannot put the app in an odd state.
    public static func shapeProblems(in look: Look) -> [String] {
        var out: [String] = []
        if !["auto", "light", "dark"].contains(look.scheme) { out.append("scheme must be auto, light or dark") }
        if !["sidebar", "top"].contains(look.layout.tabs) { out.append("layout.tabs must be sidebar or top") }
        if !["left", "right"].contains(look.layout.sidebar) { out.append("layout.sidebar must be left or right") }
        if !["left", "right"].contains(look.layout.assistant) { out.append("layout.assistant must be left or right") }
        if look.layout.sidebar == look.layout.assistant { out.append("the sidebar and the Assistant cannot be on the same side") }
        if !(10...20).contains(look.type.size) { out.append("type.size must be between 10 and 20") }
        if !(0...28).contains(look.corners.panel) || !(0...16).contains(look.corners.control) { out.append("corners are out of range") }
        if !(0.1...1.2).contains(look.motion.response) || !(0.4...1).contains(look.motion.damping) { out.append("motion is out of range") }
        for (label, value) in [("ground", look.colors.ground), ("panel", look.colors.panel), ("raised", look.colors.raised),
                               ("ink", look.colors.ink), ("ink2", look.colors.ink2), ("accent", look.colors.accent), ("line", look.colors.line)] {
            if !value.isEmpty, RGB(css: value) == nil { out.append("colors.\(label) is not a colour") }
        }
        if look.colors.toolbar != "site", RGB(css: look.colors.toolbar) == nil { out.append("colors.toolbar must be \"site\" or a colour") }
        return out
    }
}
