import Foundation

/// A site's brand colour, read from its icon: the one strong colour that clearly wins, like Reddit's
/// orange or YouTube's red. Black-and-white icons (GitHub, X) and icons with several colours (Google)
/// have none, and the window keeps the colour at the top of the page.
public enum BrandColor {
    /// One pixel, each part from 0 to 1, not premultiplied.
    public struct Pixel: Sendable {
        public var r, g, b, a: Double
        public init(r: Double, g: Double, b: Double, a: Double) { self.r = r; self.g = g; self.b = b; self.a = a }
    }

    public static func pick(_ pixels: [Pixel]) -> RGB? {
        var seen = 0
        var hues = [[Pixel]](repeating: [], count: 24)
        for p in pixels where p.a > 0.5 {
            seen += 1
            let high = max(p.r, p.g, p.b), low = min(p.r, p.g, p.b), spread = high - low
            // Greys, near-blacks and pale tints are not the brand.
            guard high >= 0.35, spread / high >= 0.45 else { continue }
            var hue: Double
            if high == p.r { hue = (p.g - p.b) / spread } else if high == p.g { hue = (p.b - p.r) / spread + 2 } else { hue = (p.r - p.g) / spread + 4 }
            hue *= 60
            if hue < 0 { hue += 360 }
            hues[min(23, Int(hue / 15))].append(p)
        }
        let coloured = hues.reduce(0) { $0 + $1.count }
        guard seen > 0, coloured > 0, Double(coloured) / Double(seen) >= 0.12 else { return nil }
        // The strongest run of three neighbouring hues (45°), round the circle.
        var best = 0, bestCount = 0
        for i in 0..<24 {
            let count = hues[(i + 23) % 24].count + hues[i].count + hues[(i + 1) % 24].count
            if count > bestCount { best = i; bestCount = count }
        }
        // Several colours, none clearly ahead: no single brand colour.
        guard Double(bestCount) / Double(coloured) >= 0.6 else { return nil }
        let chosen = hues[(best + 23) % 24] + hues[best] + hues[(best + 1) % 24]
        // The fuller pixels count more, so soft edges do not wash the colour out.
        var r = 0.0, g = 0.0, b = 0.0, weight = 0.0
        for p in chosen {
            let high = max(p.r, p.g, p.b)
            let w = (high - min(p.r, p.g, p.b)) / high
            r += p.r * w; g += p.g * w; b += p.b * w; weight += w
        }
        return RGB(r: r / weight, g: g / weight, b: b / weight)
    }
}

extension RGB {
    /// A brand colour as the window's background. White text goes on it, so it is deepened until that
    /// text reads (4.5:1). A light brand colour, like yellow, stays as it is and takes dark text.
    public var windowGround: (fill: RGB, lightText: Bool) {
        if luminance > 0.5 { return (self, false) }
        let white = RGB(r: 1, g: 1, b: 1), black = RGB(r: 0, g: 0, b: 0)
        var fill = self
        for _ in 0..<60 where fill.contrast(with: white) < 4.5 { fill = fill.mixed(with: black, 0.02) }
        return (fill, true)
    }
}
