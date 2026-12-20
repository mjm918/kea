import Foundation

/// The colours Kea takes from the open site, so the whole window can match it.
public struct SitePalette: Equatable, Sendable {
    /// The colour at the top of the page, or the one the site states as its own. The window takes it.
    public var bar: RGB
    /// The page's own background.
    public var page: RGB
    /// The site's stand-out colour, when it has one that reads on the bar.
    public var accent: RGB?
    /// The site's own main button, and the text it puts on it. Kea's main buttons take them.
    public var button: RGB?
    public var buttonInk: RGB?

    public init(bar: RGB, page: RGB, accent: RGB? = nil, button: RGB? = nil, buttonInk: RGB? = nil) {
        self.bar = bar
        self.page = page
        self.accent = accent
        self.button = button
        self.buttonInk = buttonInk
    }

    /// Reads what the page script found. `stated` is the theme colour the site gives itself, if any.
    public init?(report: JSONValue, stated: RGB?) {
        func one(_ key: String) -> RGB? { report[key]?.stringValue.flatMap { RGB(css: $0) } }
        func many(_ key: String) -> [RGB] { (report[key]?.arrayValue ?? []).compactMap { $0.stringValue.flatMap { RGB(css: $0) } } }
        guard let page = one("page") else { return nil }
        let bar = stated ?? one("bar") ?? page
        let pairs = (report["buttonPairs"]?.arrayValue ?? []).compactMap { item -> (RGB, RGB?)? in
            let parts = (item.stringValue ?? "").components(separatedBy: "|")
            guard let fill = parts.first.flatMap({ RGB(css: $0) }) else { return nil }
            return (fill, parts.count > 1 ? RGB(css: parts[1]) : nil)
        }
        let button = SitePalette.pickButton(pairs, on: bar)
        self.init(bar: bar, page: page,
                  accent: SitePalette.pickAccent(stated: one("accent"), buttons: many("buttons"), links: many("links"), on: bar),
                  button: button?.fill, buttonInk: button?.ink)
    }

    /// The site's main button: the most used coloured button that stands off the bar, else the most used
    /// dark or light one. Its text colour comes with it when that text reads on it.
    public static func pickButton(_ pairs: [(RGB, RGB?)], on bar: RGB) -> (fill: RGB, ink: RGB?)? {
        let standing = pairs.filter { $0.0.contrast(with: bar) >= 1.35 || ($0.0.isVivid && $0.0.hex != bar.hex) }
        for group in [standing.filter { $0.0.isVivid }, standing] {
            var uses: [String: Int] = [:], first: [String: Int] = [:], byHex: [String: RGB] = [:], inks: [String: [RGB]] = [:]
            for (index, pair) in group.enumerated() {
                let hex = pair.0.hex
                uses[hex, default: 0] += 1
                if first[hex] == nil { first[hex] = index }
                byHex[hex] = pair.0
                if let ink = pair.1 { inks[hex, default: []].append(ink) }
            }
            guard let best = uses.max(by: { a, b in a.value != b.value ? a.value < b.value : first[a.key]! > first[b.key]! }),
                  let fill = byHex[best.key] else { continue }
            let ink = inks[best.key]?.first { $0.contrast(with: fill) >= 3 }
            return (fill, ink)
        }
        return nil
    }

    /// The link colours a page gets when it sets none. They say nothing about the site.
    static let plainLinks: Set<String> = ["#0000EE", "#551A8B", "#0000FF"]

    /// How far two colours must be apart for one to read on the other as a button or a line.
    public static let enoughContrast = 2.2

    /// The site's own stand-out colour: the one it states, else its most used button colour, else its most
    /// used link colour. Greys, and colours that would not show on the bar, are passed over.
    public static func pickAccent(stated: RGB?, buttons: [RGB], links: [RGB], on bar: RGB) -> RGB? {
        func fits(_ c: RGB) -> Bool {
            c.isVivid && c.contrast(with: bar) >= enoughContrast && !plainLinks.contains(c.hex)
        }
        if let stated, fits(stated) { return stated }
        for group in [buttons, links] {
            var uses: [String: Int] = [:]
            var first: [String: Int] = [:]
            var byHex: [String: RGB] = [:]
            for (index, colour) in group.enumerated() where fits(colour) {
                uses[colour.hex, default: 0] += 1
                if first[colour.hex] == nil { first[colour.hex] = index }
                byHex[colour.hex] = colour
            }
            // Most used wins. A tie goes to the one that comes first on the page.
            let best = uses.max { a, b in a.value != b.value ? a.value < b.value : first[a.key]! > first[b.key]! }
            if let best, let colour = byHex[best.key] { return colour }
        }
        return nil
    }

    /// The colour for main buttons and the loading line: the site's own when it has one, else `usual`
    /// (the Mac's accent) when that shows on the bar, else plain black or white.
    public func accent(usual: RGB) -> RGB {
        if let accent { return accent }
        if usual.contrast(with: bar) >= SitePalette.enoughContrast { return usual }
        return bar.prefersLightText ? RGB(r: 1, g: 1, b: 1) : RGB(r: 0, g: 0, b: 0)
    }

    /// What cards and bars over the page are filled with: the bar colour, lifted a little on dark sites
    /// so they stand off the window.
    public var surface: RGB {
        bar.prefersLightText ? bar.mixed(with: RGB(r: 1, g: 1, b: 1), 0.08) : bar
    }
}

extension RGB {
    /// Enough colour to read as a colour, not as a grey, black or white.
    public var isVivid: Bool {
        let high = max(r, g, b), low = min(r, g, b)
        return high >= 0.3 && (high - low) / high >= 0.35
    }

    /// This colour with some of another mixed in. 0 is all this one, 1 is all the other.
    public func mixed(with other: RGB, _ amount: Double) -> RGB {
        let t = min(max(amount, 0), 1)
        return RGB(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t)
    }
}
