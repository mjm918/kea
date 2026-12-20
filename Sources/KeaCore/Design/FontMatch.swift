import Foundation

/// "What font is this?": whether a font is free to use, and free fonts that look close to it.
public enum FontMatch {
    public struct Answer: Equatable, Sendable {
        public var name: String
        /// Free for anyone to use (an open licence, such as Google Fonts).
        public var isFree: Bool
        /// Free fonts that look close, best first. Empty when the font is free itself.
        public var alternatives: [String]
        /// A word on the licence, when it is not a plain yes or no.
        public var note: String?
    }

    /// Fonts with open licences that people use most. Lowercased.
    static let free: Set<String> = [
        "inter", "roboto", "roboto flex", "open sans", "lato", "montserrat", "poppins", "source sans 3", "source sans pro",
        "noto sans", "noto serif", "raleway", "nunito", "nunito sans", "ubuntu", "work sans", "dm sans", "dm serif display",
        "figtree", "manrope", "outfit", "plus jakarta sans", "rubik", "karla", "mulish", "oswald", "playfair display",
        "merriweather", "lora", "pt sans", "pt serif", "eb garamond", "cormorant garamond", "libre baskerville",
        "libre caslon text", "jetbrains mono", "fira code", "fira sans", "fira mono", "ibm plex sans", "ibm plex mono",
        "ibm plex serif", "space grotesk", "space mono", "archivo", "barlow", "cabin", "josefin sans", "quicksand",
        "bebas neue", "crimson pro", "crimson text", "source serif 4", "source serif pro", "source code pro", "jost",
        "arimo", "tinos", "cousine", "gelasio", "inconsolata", "courier prime", "comic neue", "hanken grotesk", "geist",
        "geist mono", "public sans", "red hat display", "red hat text", "lexend", "sora", "urbanist", "epilogue",
        "be vietnam pro", "onest", "instrument sans", "instrument serif", "bodoni moda", "spectral", "literata",
        "atkinson hyperlegible", "fraunces", "dm mono", "overpass", "heebo", "hind", "mukta", "titillium web", "exo 2",
        "libre franklin", "zilla slab", "roboto slab", "roboto mono", "roboto serif", "noto sans mono", "anton",
        "abril fatface", "dancing script", "pacifico", "caveat", "satisfy", "great vibes", "lobster", "liberation sans",
        "liberation serif", "dejavu sans", "open sans condensed", "albert sans", "schibsted grotesk", "bricolage grotesque",
    ]

    /// Close free fonts for well-known paid or system fonts. Lowercased keys.
    static let close: [String: [String]] = [
        "helvetica": ["Inter", "Arimo"], "helvetica neue": ["Inter", "Arimo"], "neue haas grotesk": ["Inter", "Arimo"],
        "arial": ["Arimo", "Liberation Sans"], "univers": ["Roboto", "Arimo"], "akzidenz-grotesk": ["Inter", "Work Sans"],
        "aktiv grotesk": ["Inter", "Hanken Grotesk"], "söhne": ["Inter", "Hanken Grotesk"], "sohne": ["Inter", "Hanken Grotesk"],
        "graphik": ["Inter", "Manrope"], "circular": ["DM Sans", "Figtree"], "circular std": ["DM Sans", "Figtree"],
        "gt walsheim": ["Outfit", "Plus Jakarta Sans"], "gt america": ["Inter", "Public Sans"], "proxima nova": ["Figtree", "Montserrat"],
        "gotham": ["Montserrat", "Outfit"], "avenir": ["Nunito Sans", "Figtree"], "avenir next": ["Nunito Sans", "Mulish"],
        "futura": ["Jost", "Outfit"], "futura pt": ["Jost", "Outfit"], "brandon grotesque": ["Josefin Sans", "Raleway"],
        "gill sans": ["Lato", "Cabin"], "frutiger": ["Hind", "Noto Sans"], "myriad pro": ["Source Sans 3", "PT Sans"],
        "myriad": ["Source Sans 3", "PT Sans"], "din": ["Barlow", "Roboto Condensed"], "din next": ["Barlow", "Roboto"],
        "trade gothic": ["Oswald", "Archivo"], "museo sans": ["Mulish", "Nunito Sans"], "segoe ui": ["Open Sans", "Noto Sans"],
        "lucida grande": ["Open Sans", "Noto Sans"], "verdana": ["DejaVu Sans", "Noto Sans"], "tahoma": ["PT Sans", "Noto Sans"],
        "sf pro": ["Inter"], "sf pro rounded": ["Nunito"], "sf pro text": ["Inter"], "sf pro display": ["Inter"], "san francisco": ["Inter"], "system-ui": ["Inter"],
        "-apple-system": ["Inter"], "blinkmacsystemfont": ["Inter"], "new york": ["Source Serif 4", "Literata"],
        "times new roman": ["Tinos", "Liberation Serif"], "times": ["Tinos", "Liberation Serif"], "georgia": ["Gelasio", "Literata"],
        "garamond": ["EB Garamond", "Cormorant Garamond"], "adobe garamond": ["EB Garamond"], "baskerville": ["Libre Baskerville"],
        "didot": ["Playfair Display", "Bodoni Moda"], "bodoni": ["Bodoni Moda"], "caslon": ["Libre Caslon Text"],
        "minion pro": ["Crimson Pro", "Source Serif 4"], "tiempos": ["Source Serif 4", "Literata"], "tiempos text": ["Source Serif 4", "Literata"],
        "freight text": ["Crimson Pro", "Lora"], "chronicle": ["Spectral", "Libre Caslon Text"], "palatino": ["EB Garamond", "Crimson Pro"],
        "courier": ["Courier Prime"], "courier new": ["Courier Prime", "Cousine"], "menlo": ["JetBrains Mono", "Fira Code"],
        "sf mono": ["JetBrains Mono", "Geist Mono"], "monaco": ["Fira Mono", "JetBrains Mono"], "consolas": ["Inconsolata", "Source Code Pro"],
        "comic sans ms": ["Comic Neue"], "impact": ["Anton", "Oswald"],
    ]

    static let apple: Set<String> = ["sf pro", "sf pro rounded", "sf pro text", "sf pro display", "san francisco", "new york", "sf mono", "system-ui", "-apple-system", "blinkmacsystemfont"]

    public static func lookup(_ family: String) -> Answer {
        let name = family.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).trimmingCharacters(in: .whitespaces)
        let key = normalized(name)
        if free.contains(key) { return Answer(name: name, isFree: true, alternatives: []) }
        let alternatives = close[key] ?? close[stripped(key)] ?? []
        if free.contains(stripped(key)) { return Answer(name: name, isFree: true, alternatives: []) }
        if apple.contains(key) {
            return Answer(name: name, isFree: false, alternatives: alternatives,
                          note: "Apple's own font: free in apps for Apple devices, not for websites.")
        }
        return Answer(name: name, isFree: false, alternatives: alternatives)
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "_", with: " ").split(separator: " ").joined(separator: " ")
    }

    /// Drops the endings fonts often carry: "Inter Variable", "Proxima Nova Bold", "Avenir Next LT Pro".
    static func stripped(_ key: String) -> String {
        var words = key.split(separator: " ").map(String.init)
        let endings: Set<String> = ["variable", "var", "vf", "web", "webfont", "lt", "pro", "std", "regular", "medium", "bold",
                                    "light", "book", "text", "display", "semibold", "black", "thin", "condensed", "italic"]
        while words.count > 1, let last = words.last, endings.contains(last) { words.removeLast() }
        return words.joined(separator: " ")
    }
}
