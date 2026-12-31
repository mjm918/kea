import Foundation

/// The stickers and shapes that come with Kea, as SVG, so a Nest looks the same in Kea and on a shared page.
public enum NestArt {
    public struct Sticker: Sendable, Identifiable {
        public var id: String
        public var name: String
        /// Drawn in a box of 96 by 96.
        public var svg: String
    }

    /// A sticker as a file. Its art sits in a box of 96 by 96.
    public static func sticker(_ id: String) -> String? {
        stickers.first { $0.id == id }.map { "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 96 96\" width=\"96\" height=\"96\"><defs>\(shades)</defs>\($0.svg)</svg>" }
    }

    /// The colours of the bird.
    public static let shades = #"""
<linearGradient id="kb" x1="640" y1="210" x2="250" y2="900" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#8AD6FF"/><stop offset=".36" stop-color="#1E88F6"/><stop offset=".7" stop-color="#2153D4"/><stop offset="1" stop-color="#1E2C85"/></linearGradient><linearGradient id="kw" x1="285" y1="530" x2="600" y2="720" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#0FB9C6"/><stop offset=".55" stop-color="#215CCB"/><stop offset="1" stop-color="#2C2F95"/></linearGradient><linearGradient id="ko" x1="290" y1="700" x2="620" y2="700" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#FFC533"/><stop offset="1" stop-color="#FF9020"/></linearGradient><linearGradient id="kk" x1="690" y1="330" x2="840" y2="600" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#7C7C7E"/><stop offset="1" stop-color="#363842"/></linearGradient>
"""#

    public static let stickers: [Sticker] = [
        Sticker(id: "kea", name: "Kea", svg: ##"<g transform="translate(-9 -20) scale(.113)"><g stroke="#FFFFFF" stroke-width="84" stroke-linejoin="round" fill="#FFFFFF"><path d="M500 200C600 200 690 250 716 340L726 470C728 500 732 525 737 545C775 660 735 760 655 830C580 895 450 912 345 880C280 858 225 872 160 896C120 908 108 870 140 838C185 785 225 740 237 665C237 560 255 450 298 372C340 272 405 200 500 200Z"/><path d="M675 329C790 300 870 400 856 525C856 575 830 603 804 596C797 540 765 500 718 492C690 440 668 385 675 329Z"/></g><path d="M500 200C600 200 690 250 716 340L726 470C728 500 732 525 737 545C775 660 735 760 655 830C580 895 450 912 345 880C280 858 225 872 160 896C120 908 108 870 140 838C185 785 225 740 237 665C237 560 255 450 298 372C340 272 405 200 500 200Z" fill="url(#kb)"/><path d="M285 690C300 720 330 740 372 754C480 800 590 740 623 648C605 750 530 818 440 817C360 815 305 765 285 690Z" fill="url(#ko)"/><g><path d="M297 527C420 475 570 530 606 664C545 735 465 757 410 757C370 755 340 748 314 733C265 680 260 605 297 527Z" fill="url(#kw)"/></g><path d="M675 329C790 300 870 400 856 525C856 575 830 603 804 596C797 540 765 500 718 492C690 440 668 385 675 329Z" fill="url(#kk)"/><ellipse cx="615" cy="402" rx="73" ry="77" fill="#EDF6FF"/><g><ellipse cx="615" cy="402" rx="47" ry="52" fill="#141414"/><circle cx="629" cy="384" r="17" fill="#FFFFFF"/><circle cx="599" cy="423" r="8" fill="#B5B5B5"/></g></g>"##),
        Sticker(id: "star", name: "Star", svg: ##"<path d="M48 14l10 21.5 23.5 3-17.3 16.2 4.5 23.300L48 66.5 27.3 78l4.5-23.300L14.5 38.500l23.5-3z" fill="#FFFFFF" stroke="#FFFFFF" stroke-width="9" stroke-linejoin="round"/><path d="M48 14l10 21.5 23.5 3-17.3 16.2 4.5 23.300L48 66.5 27.3 78l4.5-23.300L14.5 38.500l23.5-3z" fill="#FFB800"/>"##),
        Sticker(id: "heart", name: "Heart", svg: ##"<path d="M48 80C22 63 12 49 12 35c0-11 8-19 18-19 8 0 14 4 18 11 4-7 10-11 18-11 10 0 18 8 18 19 0 14-10 28-36 45z" fill="#FFFFFF" stroke="#FFFFFF" stroke-width="9" stroke-linejoin="round"/><path d="M48 80C22 63 12 49 12 35c0-11 8-19 18-19 8 0 14 4 18 11 4-7 10-11 18-11 10 0 18 8 18 19 0 14-10 28-36 45z" fill="#FF3B4E"/><path d="M24 34c0-5 3-8 7-8" fill="none" stroke="#FFFFFF" stroke-width="5" stroke-linecap="round" opacity=".75"/>"##),
        Sticker(id: "done", name: "Done", svg: ##"<path d="M48 12a36 36 0 1 1 0 72 36 36 0 0 1 0-72z" fill="#FFFFFF" stroke="#FFFFFF" stroke-width="9" stroke-linejoin="round"/><path d="M48 12a36 36 0 1 1 0 72 36 36 0 0 1 0-72z" fill="#1E9E46"/><path d="m32 49 11 11 22-24" fill="none" stroke="#FFFFFF" stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/>"##),
        Sticker(id: "idea", name: "Idea", svg: ##"<path d="M48 12c-15 0-26 11-26 25 0 9 4 14 9 20 3 3 4 6 4 10h26c0-4 1-7 4-10 5-6 9-11 9-20 0-14-11-25-26-25z" fill="#FFFFFF" stroke="#FFFFFF" stroke-width="9" stroke-linejoin="round"/><path d="M36 71h24v5a7 7 0 0 1-7 7H43a7 7 0 0 1-7-7z" fill="#FFFFFF" stroke="#FFFFFF" stroke-width="9" stroke-linejoin="round"/><path d="M48 12c-15 0-26 11-26 25 0 9 4 14 9 20 3 3 4 6 4 10h26c0-4 1-7 4-10 5-6 9-11 9-20 0-14-11-25-26-25z" fill="#FFC21A"/><path d="M36 71h24v5a7 7 0 0 1-7 7H43a7 7 0 0 1-7-7z" fill="#5B6070"/><path d="M41 42l7 7 7-7M48 49v16" fill="none" stroke="#8A5A00" stroke-width="4" stroke-linecap="round" stroke-linejoin="round"/>"##),
        Sticker(id: "ask", name: "Question", svg: ##"<path d="M20 16h56a10 10 0 0 1 10 10v28a10 10 0 0 1-10 10H50L34 80V64H20a10 10 0 0 1-10-10V26a10 10 0 0 1 10-10z" fill="#FFFFFF" stroke="#FFFFFF" stroke-width="9" stroke-linejoin="round"/><path d="M20 16h56a10 10 0 0 1 10 10v28a10 10 0 0 1-10 10H50L34 80V64H20a10 10 0 0 1-10-10V26a10 10 0 0 1 10-10z" fill="#5856D6"/><path d="M40 34c0-10 17-10 17 0 0 6-8.5 6-8.5 12" fill="none" stroke="#FFFFFF" stroke-width="6" stroke-linecap="round"/><circle cx="48.5" cy="54" r="3.8" fill="#FFFFFF"/>"##),
        Sticker(id: "mug", name: "Coffee", svg: ##"<path d="M20 28h44v38a12 12 0 0 1-12 12H32a12 12 0 0 1-12-12z" fill="#FFFFFF" stroke="#FFFFFF" stroke-width="9" stroke-linejoin="round"/><path d="M64 36h6a11 11 0 0 1 0 22h-6v-7h5a4 4 0 0 0 0-8h-5z" fill="#FFFFFF" stroke="#FFFFFF" stroke-width="9" stroke-linejoin="round"/><path d="M20 28h44v38a12 12 0 0 1-12 12H32a12 12 0 0 1-12-12z" fill="#27506B"/><path d="M64 36h6a11 11 0 0 1 0 22h-6v-7h5a4 4 0 0 0 0-8h-5z" fill="#27506B"/><path d="M34 20c-3-4 3-6 0-10M46 20c-3-4 3-6 0-10" fill="none" stroke="#8C97A8" stroke-width="4" stroke-linecap="round"/><path d="M26 40h32" stroke="#FFFFFF" stroke-width="4" opacity=".4"/>"##),
        Sticker(id: "yes", name: "Yes!", svg: ##"<g transform="rotate(-6 48 48)"><rect x="12.0" y="27" width="72" height="42" rx="13" fill="#FFFFFF"/><rect x="17.0" y="32" width="62" height="32" rx="9" fill="#0A64F0"/><path d="M30.3 55.0L30.3 50.2L25.5 40.9L29.3 40.9L32.0 46.7L32.2 46.7L34.9 40.9L38.8 40.9L33.9 50.2L33.9 55.0ZM40.4 55.0L40.4 40.9L50.1 40.9L50.1 43.8L44.0 43.8L44.0 46.6L49.7 46.6L49.7 49.2L44.0 49.2L44.0 52.1L50.1 52.1L50.1 55.0ZM57.8 55.3Q56.0 55.3 54.7 54.8Q53.4 54.3 52.7 53.4Q52.0 52.4 51.9 51.1L51.9 51.0L55.3 51.0L55.3 51.0Q55.4 51.5 55.7 51.8Q56.0 52.2 56.6 52.3Q57.1 52.5 57.8 52.5Q58.5 52.5 59.0 52.3Q59.6 52.1 59.8 51.8Q60.1 51.5 60.1 51.0L60.1 51.0Q60.1 50.4 59.6 50.1Q59.1 49.8 57.9 49.5L56.4 49.2Q54.9 49.0 54.0 48.4Q53.0 47.8 52.6 47.0Q52.1 46.2 52.1 45.1L52.1 45.1Q52.1 43.7 52.9 42.7Q53.6 41.7 54.8 41.1Q56.1 40.6 57.7 40.6Q59.5 40.6 60.7 41.1Q62.0 41.6 62.6 42.6Q63.3 43.6 63.4 44.8L63.4 45.0L60.1 45.0L60.1 44.8Q60.0 44.4 59.7 44.1Q59.4 43.7 58.9 43.6Q58.4 43.4 57.8 43.4Q57.1 43.4 56.6 43.6Q56.2 43.7 55.9 44.1Q55.7 44.4 55.7 44.8L55.7 44.8Q55.7 45.2 55.9 45.5Q56.1 45.8 56.6 46.0Q57.1 46.2 57.9 46.3L59.3 46.6Q60.8 46.9 61.8 47.4Q62.8 47.9 63.2 48.7Q63.7 49.5 63.7 50.7L63.7 50.7Q63.7 52.1 63.0 53.1Q62.3 54.2 60.9 54.8Q59.6 55.3 57.8 55.3ZM66.3 50.3L66.0 40.9L69.7 40.9L69.4 50.3ZM67.9 55.3Q67.0 55.3 66.5 54.8Q65.9 54.3 65.9 53.5Q65.9 52.7 66.5 52.2Q67.0 51.7 67.9 51.7Q68.8 51.7 69.3 52.2Q69.9 52.7 69.9 53.5Q69.9 54.3 69.3 54.8Q68.8 55.3 67.9 55.3Z" fill="#FFFFFF"/></g>"##),
        Sticker(id: "later", name: "Later", svg: ##"<g transform="rotate(5 48 48)"><rect x="6.0" y="27" width="84" height="42" rx="13" fill="#FFFFFF"/><rect x="11.0" y="32" width="74" height="32" rx="9" fill="#D6480B"/><path d="M18.1 55.0L18.1 40.9L21.6 40.9L21.6 52.1L27.6 52.1L27.6 55.0ZM28.6 55.0L33.3 40.9L36.5 40.9L36.5 44.0L35.5 44.0L32.4 55.0ZM31.4 51.9L32.2 49.3L38.8 49.3L39.6 51.9ZM38.7 55.0L35.6 44.0L35.6 40.9L37.7 40.9L42.5 55.0ZM45.9 55.0L45.9 43.8L41.9 43.8L41.9 40.9L53.5 40.9L53.5 43.8L49.5 43.8L49.5 55.0ZM55.4 55.0L55.4 40.9L65.0 40.9L65.0 43.8L58.9 43.8L58.9 46.6L64.6 46.6L64.6 49.2L58.9 49.2L58.9 52.1L65.0 52.1L65.0 55.0ZM67.4 55.0L67.4 40.9L73.5 40.9Q75.2 40.9 76.4 41.5Q77.6 42.0 78.2 43.1Q78.8 44.1 78.8 45.6L78.8 45.6Q78.8 46.9 78.2 48.0Q77.6 49.1 76.4 49.6L79.2 55.0L75.2 55.0L72.8 50.1Q72.8 50.1 72.7 50.1Q72.7 50.1 72.6 50.1L71.0 50.1L71.0 55.0ZM71.0 47.6L73.1 47.6Q74.1 47.6 74.6 47.1Q75.2 46.5 75.2 45.6L75.2 45.6Q75.2 44.7 74.6 44.2Q74.0 43.6 73.1 43.6L71.0 43.6Z" fill="#FFFFFF"/></g>"##),
    ]

    // MARK: Shapes

    public struct Shape: Sendable, Identifiable {
        public var id: String
        public var name: String
        public var w: Double
        public var h: Double
    }

    public static let shapes: [Shape] = [
        Shape(id: "box", name: "Box", w: 168, h: 96), Shape(id: "oval", name: "Circle", w: 150, h: 112), Shape(id: "diamond", name: "Diamond", w: 158, h: 132),
        Shape(id: "bubble", name: "Speech", w: 176, h: 124), Shape(id: "tri", name: "Triangle", w: 150, h: 128), Shape(id: "pointer", name: "Arrow", w: 172, h: 104),
    ]

    /// The outline of a shape as SVG path data, for any size.
    public static func outline(_ id: String, w: Double, h: Double) -> String {
        let e = 2.0, l = e, t = e, r = w - e, b = h - e, mx = w / 2, my = h / 2
        func n(_ value: Double) -> String { String(format: "%.1f", value) }
        func p(_ x: Double, _ y: Double) -> String { n(x) + " " + n(y) }
        func round(_ l: Double, _ t: Double, _ r: Double, _ b: Double, _ q: Double, tail: Double? = nil) -> String {
            var d = "M" + p(l + q, t) + "L" + p(r - q, t) + "Q" + p(r, t) + " " + p(r, t + q) + "L" + p(r, b - q) + "Q" + p(r, b) + " " + p(r - q, b)
            if let tail { d += "L" + p(l + w * 0.42, b) + "L" + p(l + w * 0.2, tail) + "L" + p(l + w * 0.2, b) }
            return d + "L" + p(l + q, b) + "Q" + p(l, b) + " " + p(l, b - q) + "L" + p(l, t + q) + "Q" + p(l, t) + " " + p(l + q, t) + "Z"
        }
        switch id {
        case "oval":
            let kx = (r - l) / 2 * 0.5523, ky = (b - t) / 2 * 0.5523
            var d = "M" + p(mx, t)
            d += "C" + p(mx + kx, t) + " " + p(r, my - ky) + " " + p(r, my)
            d += "C" + p(r, my + ky) + " " + p(mx + kx, b) + " " + p(mx, b)
            d += "C" + p(mx - kx, b) + " " + p(l, my + ky) + " " + p(l, my)
            d += "C" + p(l, my - ky) + " " + p(mx - kx, t) + " " + p(mx, t) + "Z"
            return d
        case "diamond": return "M" + p(mx, t) + "L" + p(r, my) + "L" + p(mx, b) + "L" + p(l, my) + "Z"
        case "tri": return "M" + p(mx, t) + "L" + p(r, b) + "L" + p(l, b) + "Z"
        case "bubble": return round(l, t, r, b - h * 0.17, 14, tail: b)
        case "pointer":
            let neck = r - min(h * 0.55, w * 0.45), a = h * 0.24
            return "M" + p(l, t + a) + "L" + p(neck, t + a) + "L" + p(neck, t) + "L" + p(r, my) + "L" + p(neck, b) + "L" + p(neck, b - a) + "L" + p(l, b - a) + "Z"
        default: return round(l, t, r, b, 13)
        }
    }

    /// Where the words on a shape go, as shares of its size: left, top, right, bottom.
    public static func inside(_ id: String) -> (l: Double, t: Double, r: Double, b: Double) {
        switch id {
        case "oval": (0.14, 0.16, 0.14, 0.16)
        case "diamond": (0.24, 0.26, 0.24, 0.26)
        case "tri": (0.26, 0.46, 0.26, 0.06)
        case "bubble": (0.07, 0.06, 0.07, 0.23)
        case "pointer": (0.06, 0.27, 0.22, 0.27)
        default: (0.07, 0.08, 0.07, 0.08)
        }
    }
}
