import AppKit
import KeaCore
import SwiftUI

/// A Look, turned into things SwiftUI can draw with.
struct Theme: Equatable {
    var look: Look

    var usesGlass: Bool { look.glass.enabled && look.colors.panel.isEmpty }

    var ground: Color { color(look.colors.ground) ?? Color(nsColor: .windowBackgroundColor) }
    var panel: Color { color(look.colors.panel) ?? Color(nsColor: .windowBackgroundColor) }
    var raised: Color { color(look.colors.raised) ?? Color.primary.opacity(0.06) }
    var ink: Color { color(look.colors.ink) ?? Color.primary }
    // A plain see-through tone, not the system's "secondary" style: that one turns faint on frosted glass.
    var ink2: Color { color(look.colors.ink2) ?? Color.primary.opacity(0.62) }
    var accent: Color { color(look.colors.accent) ?? Color.accentColor }
    var line: Color { color(look.colors.line) ?? Color.primary.opacity(0.1) }
    /// A soft fill for the row under the pointer and the selected row.
    var hover: Color { (color(look.colors.ink) ?? Color.primary).opacity(0.05) }
    var selected: Color { (color(look.colors.ink) ?? Color.primary).opacity(0.1) }

    var panelRadius: CGFloat { look.corners.panel }
    var controlRadius: CGFloat { look.corners.control }
    var size: CGFloat { look.type.size }

    var spring: Animation { .spring(response: look.motion.response, dampingFraction: look.motion.damping) }
    /// The same, for a slide that goes on at the speed the fingers had.
    var bounce: Spring { Spring(response: look.motion.response, dampingRatio: look.motion.damping) }

    var scheme: ColorScheme? {
        switch look.scheme {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    func font(_ delta: CGFloat = 0, weight: Font.Weight = .regular, title: Bool = false) -> Font {
        let family = title ? look.type.title : look.type.body
        let points = size + delta
        switch family {
        case "system", "": return .system(size: points, weight: weight)
        case "serif": return .system(size: points, weight: weight, design: .serif)
        case "mono": return .system(size: points, weight: weight, design: .monospaced)
        case "rounded": return .system(size: points, weight: weight, design: .rounded)
        default: return .custom(family, size: points).weight(weight)
        }
    }

    private func color(_ css: String) -> Color? {
        guard let rgb = RGB(css: css) else { return nil }
        return Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b)
    }
}

extension EnvironmentValues {
    @Entry var theme = Theme(look: .glass)
    /// Light or dark for panels and things over the page: the look's choice, or the Mac's.
    @Entry var baseScheme = ColorScheme.light
}

extension RGB {
    init?(_ color: NSColor?) {
        guard let c = color?.usingColorSpace(.sRGB) else { return nil }
        guard c.alphaComponent > 0.5 else { return nil }
        self.init(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent))
    }

    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }

    /// The accent as a gentle gradient: a lighter start, the colour itself, then a turn of 25°
    /// toward magenta. System blue becomes blue to indigo, a site's orange becomes orange to coral.
    var gradientStops: [RGB] {
        let ns = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        let white = RGB(r: 1, g: 1, b: 1)
        // Greys, black and white stay plain: a coloured turn would look like a mistake.
        guard s > 0.18, v > 0.2 else { return [self.mixed(with: white, 0.12), self, self.mixed(with: RGB(r: 0, g: 0, b: 0), 0.12)] }
        var toward = 300.0 / 360 - Double(h)
        if toward > 0.5 { toward -= 1 } else if toward < -0.5 { toward += 1 }
        let turn = (toward < 0 ? -1 : 1) * min(25.0 / 360, abs(toward))
        var end = Double(h) + turn
        if end < 0 { end += 1 } else if end > 1 { end -= 1 }
        let last = NSColor(hue: end, saturation: s, brightness: v * 0.96, alpha: 1).usingColorSpace(.sRGB)!
        return [self.mixed(with: white, 0.24), self, RGB(r: Double(last.redComponent), g: Double(last.greenComponent), b: Double(last.blueComponent))]
    }
}

extension RGB {
    /// A main button's gradient and its text colour, readable at 4.5:1 or better on every part.
    /// White text unless the colour is light (yellow, lime, sky): then near-black. The gradient is
    /// darkened or lightened just enough to reach that.
    /// A main button in one colour: white text, with the colour deepened until the text reads at 4.5:1, the
    /// least Apple asks for words this small. Very light colours, like a white or yellow button, take near-black text.
    var solidButton: (fill: RGB, ink: RGB) {
        let white = RGB(r: 1, g: 1, b: 1)
        if luminance > 0.55 { return (self, RGB(r: 0.11, g: 0.11, b: 0.12)) }
        var fill = self
        for _ in 0..<40 where fill.contrast(with: white) < 4.5 { fill = fill.mixed(with: RGB(r: 0, g: 0, b: 0), 0.04) }
        return (fill, white)
    }

    /// The colour of a link's words: this colour moved toward white on a dark pane, or toward black on a light
    /// one, until it stands out there. `pane` is the pane's own colour when the look names one.
    func linkInk(onDark: Bool, pane: RGB? = nil) -> RGB {
        let toward = onDark ? RGB(r: 1, g: 1, b: 1) : RGB(r: 0, g: 0, b: 0)
        var ink = self
        for _ in 0..<40 where (onDark ? ink.luminance < 0.45 : ink.luminance > 0.13) || (pane.map { ink.contrast(with: $0) < 4.5 } ?? false) {
            ink = ink.mixed(with: toward, 0.05)
        }
        return ink
    }

    var buttonColors: (stops: [RGB], ink: RGB) {
        let white = RGB(r: 1, g: 1, b: 1), dark = RGB(r: 0.07, g: 0.07, b: 0.08)
        let light = luminance > 0.4
        let ink = light ? dark : white
        let toward = light ? white : RGB(r: 0, g: 0, b: 0)
        let stops = gradientStops.map { stop -> RGB in
            var c = stop
            for _ in 0..<30 where c.contrast(with: ink) < 4.5 { c = c.mixed(with: toward, 0.05) }
            return c
        }
        return (stops, ink)
    }
}

/// Kea's icons are filled and take the text colour. SF Symbols' filled form is used when there is one;
/// arrows, chevrons, plus and close have none and stay as lines.
@MainActor
enum Symbol {
    private static var cache: [String: String] = [:]

    static func filled(_ name: String) -> String {
        if let known = cache[name] { return known }
        let wanted = name + ".fill"
        let result = name.contains(".fill") || NSImage(systemSymbolName: wanted, accessibilityDescription: nil) == nil ? name : wanted
        cache[name] = result
        return result
    }
}

/// The window itself is frosted glass: the desktop shows through, blurred. Panels sit on it directly.
struct WindowGlass: NSViewRepresentable {
    var dark: Bool

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        // The sidebar material is the see-through one: the desktop shows, blurred and brightened.
        view.material = .sidebar
        view.blendingMode = .behindWindow
        // Stays glass when the window is in the back too; by default the Mac swaps it for a solid grey.
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    }
}

extension Chrome {
    /// For main buttons, switches, the send button and the loading line.
    /// The fill of main buttons: one solid colour (the site's own button when a site is open).
    var buttonFill: Color { button }

    var accentGradient: LinearGradient {
        LinearGradient(colors: accentStops, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

extension View {
    /// Liquid Glass behind the view, not around it. Content inside glass is blended with it when the
    /// window is in front, which fades gradient buttons and coloured text. Content on top keeps its colours.
    func glassBehind<S: Shape>(_ glass: Glass, in shape: S) -> some View {
        background { Color.clear.glassEffect(glass, in: shape) }
    }
}

/// A small glass island for toolbar controls, like the toolbar groups in macOS 26.
/// Looks without glass get no island: their controls sit on the solid bar.
struct Island: ViewModifier {
    var radius: CGFloat = 10
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        if theme.usesGlass {
            content
                .frame(height: 28)
                .glassEffect(.regular, in: .rect(cornerRadius: radius, style: .continuous))
                .noWindowDrag()
        } else {
            content.frame(height: 28).noWindowDrag()
        }
    }
}

extension View {
    func island(radius: CGFloat = 11) -> some View { modifier(Island(radius: radius)) }
}

/// The surface for things that float over the page (the command bar, cards, bars):
/// frosted glass in the Apple look, a solid sheet when a look sets its own panel colour.
struct PanelSurface: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    var radius: CGFloat?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius ?? theme.panelRadius, style: .continuous)
        if theme.usesGlass, let surface = chrome.surface {
            // The window follows the site: frosted glass, filled with the site's own colour.
            content
                .background(surface.opacity(0.86), in: shape)
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(chrome.ink.opacity(0.14), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.2), radius: 22, y: 8)
        } else if theme.usesGlass {
            content
                .background(.thickMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                // A soft light along the top edge, as on real glass.
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.45), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.25)), lineWidth: 1))
                .shadow(color: .black.opacity(0.2), radius: 30, y: 12)
                .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
        } else {
            content
                .background(theme.panel, in: shape)
                .overlay(shape.strokeBorder(theme.line, lineWidth: 1))
                .shadow(color: .black.opacity(0.16), radius: 22, y: 8)
        }
    }
}

extension View {
    func panelSurface(radius: CGFloat? = nil) -> some View { modifier(PanelSurface(radius: radius)) }
}

/// Kea's buttons. Everything that acts is one of these: a solid shape with words that read on every look,
/// never a coloured word on the pane.
/// - main: the one thing you most likely want, one per place. The accent (on a site, the site's own button).
/// - the others: a soft fill and the normal text colour.
/// - danger: a delete that cannot be undone, in Kea's own screens. Solid red, white words.
/// - small: the size for a button inside a row, a banner or a card.
struct BarButtonStyle: ButtonStyle {
    var main = false
    var danger = false
    var small = false
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    /// Apple's darker red: white words read on it at 5.4:1 (they do not on the usual system red).
    static let red = Color(.sRGB, red: 0.843, green: 0, blue: 0.082)

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: small ? 6 : 7, style: .continuous)
        let solid = main || danger
        configuration.label
            .font(theme.font(small ? -1 : 0, weight: .medium))
            .foregroundStyle(danger ? Color.white : (main ? chrome.buttonInk : theme.ink))
            .padding(.horizontal, small ? 9 : 12)
            .frame(height: small ? 22 : 26)
            .background(solid ? AnyShapeStyle(danger ? Self.red : chrome.button) : AnyShapeStyle(theme.ink.opacity(hovering ? 0.18 : 0.12)), in: shape)
            .shadow(color: .black.opacity(solid ? 0.12 : 0), radius: 1, y: 0.5)
            .brightness(solid && hovering ? 0.04 : 0)
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

/// A real link: it opens a web page. Always underlined, in the accent moved lighter or darker until it reads
/// on the pane. Anything that does something else is a button (`BarButtonStyle`).
struct LinkButtonStyle: ButtonStyle {
    var size: CGFloat = 13
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size))
            .underline()
            .foregroundStyle(ink.opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.45))
            .contentShape(Rectangle())
            .pointerStyle(.link)
    }

    private var ink: Color {
        let accent = RGB(NSColor(chrome.accent)) ?? RGB(css: theme.look.colors.accent) ?? RGB(r: 0, g: 0.478, b: 1)
        // A look that names its text colour says how dark its panes are; else the window's light or dark.
        let onDark = RGB(css: theme.look.colors.ink).map { $0.luminance > 0.5 } ?? (scheme == .dark)
        return accent.linkInk(onDark: onDark, pane: RGB(css: theme.look.colors.panel)).color
    }
}

/// A plain row button: soft fill on hover, no border, same weight when selected.
struct RowButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    var selected = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
        configuration.label
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(selected ? theme.selected : (hovering || configuration.isPressed ? theme.hover : .clear), in: shape)
            // On glass the selected row catches a little light along its top edge.
            .overlay {
                if selected, theme.usesGlass {
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .clear], startPoint: .top, endPoint: .center), lineWidth: 0.5)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// A small icon button for bars.
/// The small ✕ on a tab or group: a rounded square shows behind it while the pointer is on it.
struct CloseButtonStyle: ButtonStyle {
    /// The ink to draw with, when it is not the sidebar's: the tab strip uses the site's colours.
    var tint: Color?
    /// The close cross is small and thick; other marks in a row (a tab's speaker) set their own.
    var iconSize: CGFloat = 9
    var weight: Font.Weight = .bold
    @Environment(\.theme) private var theme
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let ink = tint ?? theme.ink
        configuration.label
            .font(.system(size: iconSize, weight: weight))
            .foregroundStyle(hovering ? ink : (tint?.opacity(0.6) ?? theme.ink2))
            .frame(width: 18, height: 18)
            .background(ink.opacity(configuration.isPressed ? 0.22 : (hovering ? 0.13 : 0)),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct IconButtonStyle: ButtonStyle {
    var tint: Color
    var size: CGFloat = 30
    var iconSize: CGFloat = 14
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: iconSize, weight: .medium))
            .foregroundStyle(tint.opacity(enabled ? 1 : 0.4))
            .frame(width: size, height: size)
            .background(tint.opacity(configuration.isPressed ? 0.18 : (hovering && enabled ? 0.1 : 0)),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}
