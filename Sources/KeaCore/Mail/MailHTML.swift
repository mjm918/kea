import Foundation

/// A mail's HTML after cleaning, and what was taken out.
public struct MailSafeHTML: Equatable, Sendable {
    /// The HTML to show.
    public var html: String
    /// How many remote pictures were held back because remote loading is off.
    public var heldBack: Int
    /// How many tracking pictures were dropped. These go even when remote loading is on.
    public var trackers: Int
    /// The mail ends with a copy of an earlier mail of its conversation, and that copy is folded away.
    public var folded: Bool

    public init(html: String, heldBack: Int, trackers: Int, folded: Bool = false) {
        self.html = html
        self.heldBack = heldBack
        self.trackers = trackers
        self.folded = folded
    }
}

/// Cleans a mail's HTML before it is shown.
///
/// This is a second layer. The view that shows the mail must also turn scripts and network loads off by itself;
/// never rely on this cleaner alone.
public enum MailHTML: Sendable {
    /// Elements that go away together with everything inside them.
    private static let gone: Set<String> = [
        "script", "iframe", "object", "embed", "applet", "frame", "frameset", "noframes", "noembed",
        "svg", "math", "title", "template", "xmp", "portal", "fencedframe",
    ]
    /// Elements whose tag goes away while their inside stays.
    private static let tagOnly: Set<String> = [
        "form", "base", "link", "plaintext", "bgsound", "layer", "ilayer", "param", "audio", "video", "source", "track",
        // With scripts on, a browser reads the inside of noscript as plain text. Without the tag it is always read as tags.
        "noscript",
    ]
    /// Attributes that are always dropped.
    private static let droppedAttrs: Set<String> = [
        "action", "formaction", "form", "ping", "srcdoc", "data", "codebase", "code", "archive", "manifest",
        "autofocus", "http-equiv",
    ]
    private static let pictureAttrs: Set<String> = ["src", "poster", "background", "lowsrc", "dynsrc"]
    private static let linkSchemes: Set<String> = ["http", "https", "mailto", "tel", "sms"]

    /// Makes a mail's HTML safe to show.
    ///
    /// - Drops script, iframe, object, embed, svg, forms, meta refresh, base, every `<link>`, `on…` handlers,
    ///   and links that are not web, mail or phone links (so no `javascript:` and no `data:` links).
    /// - `data:` pictures stay. `cid:` pictures are swapped through `cid`; a nil answer drops the picture address.
    /// - With `allowRemote` off, remote pictures (src, srcset, background, CSS `url(…)`) are blanked and counted.
    /// - Tracking pixels are always dropped: remote pictures of 1×1 or hidden, and pictures from known tracker hosts.
    /// - Every link gets `rel="noopener noreferrer"`.
    ///
    /// Every tag is written out fresh from what was read, so odd spelling cannot hide a tag from this cleaner.
    ///
    /// - Parameter earlier: the mails that came before this one in its conversation. When the mail ends with a
    ///   copy of one of them, the copy is put behind a button (see `MailQuotes`).
    public static func safe(_ html: String, allowRemote: Bool, earlier: [MailQuoted] = [], cid: (String) -> String?) -> MailSafeHTML {
        var out = ""
        out.reserveCapacity(html.utf8.count)
        var held = 0
        var trackers = 0
        var skipping: (name: String, depth: Int)?
        let pieces = MailMarkup.pieces(html)
        let cut = MailQuotes.cut(pieces, earlier: earlier)
        var folded = false

        for (index, piece) in pieces.enumerated() {
            if index == cut, skipping == nil {
                // The browser closes the box by itself where the element it stands in ends.
                out += MailQuotes.fold
                folded = true
            }
            if let now = skipping {
                switch piece {
                case .open(let tag) where tag.name == now.name && !tag.selfClosing:
                    skipping = (now.name, now.depth + 1)
                case .close(let name) where name == now.name:
                    skipping = now.depth > 1 ? (now.name, now.depth - 1) : nil
                default:
                    break
                }
                continue
            }
            switch piece {
            case .text(let text):
                out += text.replacingOccurrences(of: "<", with: "&lt;")
            case .raw(let name, let content):
                if name == "style" {
                    let css = clean(css: content, allowRemote: allowRemote, cid: cid)
                    held += css.held
                    out += css.text.replacingOccurrences(of: "<", with: "")
                } else if name == "textarea" {
                    out += content.replacingOccurrences(of: "<", with: "&lt;")
                } else if name == "plaintext" {
                    out += escape(text: content)
                }
            case .close(let name):
                guard goodName(name), !gone.contains(name), !tagOnly.contains(name) else { continue }
                out += "</\(name == "image" ? "img" : name)>"
            case .open(let tag):
                guard goodName(tag.name) else { continue }
                if gone.contains(tag.name) {
                    let foreign = tag.name == "svg" || tag.name == "math"
                    if !MailMarkup.voidNames.contains(tag.name), !(foreign && tag.selfClosing) { skipping = (tag.name, 1) }
                    continue
                }
                if tagOnly.contains(tag.name) { continue }
                if tag.name == "meta", tag.has("http-equiv") { continue }
                if tag.name == "img" || tag.name == "image", isTracker(tag) {
                    trackers += 1
                    continue
                }
                out += write(tag, allowRemote: allowRemote, cid: cid, held: &held)
            }
        }
        if folded { out += "</details>" }
        return MailSafeHTML(html: out, heldBack: held, trackers: trackers, folded: folded)
    }

    /// The words of an HTML mail as plain text: no tags, no scripts or styles, one line per block.
    public static func plain(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        var out = ""
        for piece in MailMarkup.pieces(html) {
            switch piece {
            case .text(let text):
                out += MailEntities.decode(text).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            case .raw(let name, let content):
                if name == "textarea" || name == "plaintext" { out += MailEntities.decode(content) }
            case .open(let tag):
                if lineBreaks.contains(tag.name) { out += "\n" } else if tag.name == "td" || tag.name == "th" { out += " " }
            case .close(let name):
                if lineBreaks.contains(name) { out += "\n" } else if name == "td" || name == "th" { out += " " }
            }
        }
        var lines: [String] = []
        for line in MailText.tidy(out).split(separator: "\n", omittingEmptySubsequences: false) {
            let clean = MailText.squash(String(line))
            if clean.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(clean)
        }
        while lines.last?.isEmpty ?? false { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    private static let lineBreaks: Set<String> = [
        "p", "div", "br", "tr", "li", "h1", "h2", "h3", "h4", "h5", "h6", "table", "ul", "ol", "blockquote",
        "section", "article", "header", "footer", "hr", "pre", "center", "dd", "dt", "body",
    ]

    // MARK: Tags

    private static func goodName(_ name: String) -> Bool {
        guard let first = name.utf8.first, (0x61...0x7A).contains(first) || first == 0x5F || first == 0x3A else { return false }
        return name.utf8.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D || $0 == 0x5F || $0 == 0x3A || $0 == 0x2E }
    }

    private static func escape(text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
    }

    private static func escape(attr: String) -> String {
        attr.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func write(_ tag: MailTag, allowRemote: Bool, cid: (String) -> String?, held: inout Int) -> String {
        let name = tag.name == "image" ? "img" : tag.name
        let isLink = name == "a" || name == "area"
        var text = "<" + name
        var seen = Set<String>()
        var heldHere = false
        for (attr, value) in tag.attrs {
            guard goodName(attr), seen.insert(attr).inserted else { continue }
            if attr.hasPrefix("on") || droppedAttrs.contains(attr) { continue }
            var kept: String? = value
            if attr == "href" || attr == "xlink:href" {
                kept = link(value)
            } else if pictureAttrs.contains(attr) {
                switch picture(value, cid: cid) {
                case .keep(let address):
                    kept = address
                case .remote(let address):
                    kept = allowRemote ? address : nil
                    if !allowRemote { heldHere = true }
                case .drop:
                    kept = nil
                }
            } else if attr == "srcset" || attr == "imagesrcset" {
                let choices = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                let allRemote = !choices.isEmpty && choices.allSatisfy { choice in
                    remote(String(choice.split(whereSeparator: { $0.isWhitespace }).first ?? "")) != nil
                }
                kept = allRemote && allowRemote ? tidy(address: value) : nil
                if allRemote, !allowRemote { heldHere = true }
            } else if attr == "style" {
                let css = clean(css: value, allowRemote: allowRemote, cid: cid)
                held += css.held
                kept = css.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : css.text
            } else if attr == "rel", isLink {
                kept = nil
            }
            if let kept { text += " \(attr)=\"\(escape(attr: kept))\"" }
        }
        if isLink { text += " rel=\"noopener noreferrer\"" }
        if heldHere { held += 1 }
        return text + ">"
    }

    // MARK: Addresses

    /// An address the way a browser reads it: no tabs or line breaks inside, no spaces or control marks at the ends.
    static func tidy(address: String) -> String {
        var scalars = address.unicodeScalars.filter { $0 != "\t" && $0 != "\n" && $0 != "\r" }[...]
        while let first = scalars.first, first.value <= 0x20 { scalars.removeFirst() }
        while let last = scalars.last, last.value <= 0x20 { scalars.removeLast() }
        return String(String.UnicodeScalarView(scalars))
    }

    /// The scheme of a tidied address ("https", "javascript"), or nil when it has none.
    static func scheme(of address: String) -> String? {
        var name = ""
        for scalar in address.unicodeScalars {
            if scalar == ":" { return name.isEmpty ? nil : name.lowercased() }
            let letter = (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
            let other = (0x30...0x39).contains(scalar.value) || scalar == "+" || scalar == "-" || scalar == "."
            guard letter || (other && !name.isEmpty) else { return nil }
            name.unicodeScalars.append(scalar)
        }
        return nil
    }

    /// A link address that may stay, or nil.
    private static func link(_ value: String) -> String? {
        let address = tidy(address: value)
        if address.hasPrefix("#") { return address }
        if let scheme = scheme(of: address) { return linkSchemes.contains(scheme) ? address : nil }
        return address.hasPrefix("//") ? "https:" + address : nil
    }

    /// The full web address when this is a remote one, or nil.
    static func remote(_ value: String) -> String? {
        let address = tidy(address: value)
        if let scheme = scheme(of: address) { return scheme == "http" || scheme == "https" ? address : nil }
        return address.hasPrefix("//") ? "https:" + address : nil
    }

    private enum Picture {
        case keep(String), remote(String), drop
    }

    private static func picture(_ value: String, cid: (String) -> String?) -> Picture {
        if let address = remote(value) { return .remote(address) }
        let address = tidy(address: value)
        switch scheme(of: address) {
        case "data":
            return address.lowercased().hasPrefix("data:image/") ? .keep(address) : .drop
        case "cid":
            return cid(String(address.dropFirst(4))).map { .keep($0) } ?? .drop
        default:
            return .drop
        }
    }

    // MARK: Trackers

    private static let hiddenStyle = MailPattern(
        #"display\s*:\s*none|visibility\s*:\s*hidden|opacity\s*:\s*0(?:\.0+)?\s*(?:;|!|$)|(?:^|[;\s])(?:max-)?(?:width|height)\s*:\s*0(?:px)?\s*(?:;|!|$)"#)
    private static let styleWidth = MailPattern(#"(?:^|[;\s])width\s*:\s*([0-9.]+)\s*(?:px)?\s*(?:!important)?\s*(?:;|$)"#)
    private static let styleHeight = MailPattern(#"(?:^|[;\s])height\s*:\s*([0-9.]+)\s*(?:px)?\s*(?:!important)?\s*(?:;|$)"#)

    /// Hosts that only serve open-tracking pictures, with the path part that marks the tracking picture (empty: any path).
    private static let trackerHosts: [(host: String, path: String)] = [
        ("list-manage.com", "/track/open"), ("mandrillapp.com", "/track/open"), ("sendgrid.net", "/wf/open"),
        ("track.hubspot.com", ""), ("hubspotemail.net", "/e2t/"), ("mailtrack.io", ""), ("t.yesware.com", ""),
        ("mailfoogae.appspot.com", ""), ("r.superhuman.com", ""), ("track.mixmax.com", ""),
        ("google-analytics.com", "/collect"), ("awstrack.me", ""), ("pstmrk.it", "/open"), ("emltrk.com", ""),
        ("trk.klaviyomail.com", ""), ("track.customer.io", ""), ("facebook.com", "/tr"), ("doubleclick.net", ""),
        ("tracking.cirrusinsight.com", ""),
    ]

    private static func size(_ text: String?) -> Double? {
        guard let text else { return nil }
        let clean = text.trimmingCharacters(in: .whitespaces).lowercased()
        return Double(clean.hasSuffix("px") ? String(clean.dropLast(2)) : clean)
    }

    private static func isTracker(_ tag: MailTag) -> Bool {
        guard let source = tag.attr("src"), let address = remote(source) else { return false }
        let style = MailText.squash(tag.attr("style") ?? "").lowercased()
        if tag.has("hidden") || hiddenStyle.has(style) { return true }
        let widths = [size(tag.attr("width")), styleWidth.first(in: style).flatMap { Double($0[1]) }].compactMap { $0 }
        let heights = [size(tag.attr("height")), styleHeight.first(in: style).flatMap { Double($0[1]) }].compactMap { $0 }
        if let width = widths.min(), let height = heights.min(), width <= 1, height <= 1 { return true }
        guard let parts = URLComponents(string: address), let host = parts.host?.lowercased() else { return false }
        if parts.path.hasPrefix("/wf/open"), (parts.query ?? "").contains("upn=") { return true }
        return trackerHosts.contains { entry in
            (host == entry.host || host.hasSuffix("." + entry.host)) && (entry.path.isEmpty || parts.path.contains(entry.path))
        }
    }

    // MARK: CSS

    private static let cssComment = MailPattern(#"/\*[\s\S]*?(?:\*/|\z)"#)
    private static let cssImport = MailPattern(#"@import\b[^;]*;?"#)
    private static let cssURL = MailPattern(#"url\(\s*(?:"([^"]*)"|'([^']*)'|([^)(]*?))\s*\)"#)
    private static let cssRisky = ["expression(", "javascript:", "vbscript:", "behavior:", "behaviour:", "-moz-binding"]
    private static let cssWatched = ["url(", "@import", "expression(", "javascript:", "image-set(", "behavior", "-moz-binding"]

    /// Cleans a style block or a style attribute. Gives the CSS to keep and how many remote pictures were blanked.
    static func clean(css: String, allowRemote: Bool, cid: (String) -> String?) -> (text: String, held: Int) {
        guard !css.isEmpty else { return ("", 0) }
        var text = css.replacingOccurrences(of: "<!--", with: "").replacingOccurrences(of: "-->", with: "")
        text = cssComment.replacing(in: text, with: "")

        // Backslash spelling ("\75rl(") can hide a load from the checks below. If reading the backslashes
        // changes how many risky words there are, the sender is hiding something: drop all of it.
        if text.contains("\\") {
            let plainText = text.lowercased()
            let shadow = unescape(css: text).lowercased()
            for word in cssWatched where count(word, in: plainText) != count(word, in: shadow) { return ("", 0) }
        }

        // Each risky word is swapped for something harmless in one pass. Putting a word in its place (not
        // nothing) means two halves around it can never join up into the risky word again.
        text = cssImport.replacing(in: text, with: " ")
        for word in cssRisky {
            text = text.replacingOccurrences(of: word, with: "blocked ", options: .caseInsensitive)
        }
        text = text.replacingOccurrences(of: mark, with: "")

        var held = 0
        text = replaceImageSets(in: text, allowRemote: allowRemote, held: &held)

        // Good addresses are parked behind a mark, every "url(" still left is then removed (one without its
        // closing bracket would be closed by the browser and load), and the good ones are put back last.
        var out = ""
        var good: [String] = []
        var last = 0
        let whole = text as NSString
        func keep(_ address: String) {
            out += mark + String(good.count) + mark
            good.append("url(\"\(cssString(address))\")")
        }
        for hit in cssURL.all(in: text) {
            out += whole.mailCut(last, hit.start)
            last = hit.end
            let inner = hit.range(1) != nil ? hit[1] : hit.range(2) != nil ? hit[2] : hit[3]
            switch picture(inner, cid: cid) {
            case .keep(let address):
                keep(address)
            case .remote(let address):
                if allowRemote {
                    keep(address)
                } else {
                    out += "none"
                    held += 1
                }
            case .drop:
                out += "none"
            }
        }
        out += whole.mailCut(last, whole.length)
        out = out.replacingOccurrences(of: "url(", with: "none(", options: .caseInsensitive)
        for (index, address) in good.enumerated() {
            out = out.replacingOccurrences(of: mark + String(index) + mark, with: address)
        }
        return (out, held)
    }

    /// A mark no mail text keeps: it is stripped from the CSS before use.
    private static let mark = "\u{E001}"

    private static func cssString(_ address: String) -> String {
        address.replacingOccurrences(of: "\\", with: "%5C").replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
    }

    private static func count(_ word: String, in text: String) -> Int {
        text.components(separatedBy: word).count - 1
    }

    /// Reads CSS backslash spelling: "\75 " is "u", "\(" is "(".
    private static func unescape(css: String) -> String {
        var out = String.UnicodeScalarView()
        var scalars = Array(css.unicodeScalars)[...]
        while let scalar = scalars.popFirst() {
            guard scalar == "\\" else {
                out.append(scalar)
                continue
            }
            var hex = ""
            while hex.count < 6, let next = scalars.first, next.properties.isASCIIHexDigit {
                hex.unicodeScalars.append(next)
                scalars.removeFirst()
            }
            if hex.isEmpty {
                if let next = scalars.popFirst(), next != "\n" { out.append(next) }
            } else {
                if let next = scalars.first, next == " " || next == "\t" || next == "\n" { scalars.removeFirst() }
                out.append(UInt32(hex, radix: 16).flatMap(Unicode.Scalar.init) ?? "\u{FFFD}")
            }
        }
        return String(out)
    }

    /// `image-set("https://…" 1x)` loads a picture from a bare string, so with remote loading off the whole thing goes.
    private static func replaceImageSets(in css: String, allowRemote: Bool, held: inout Int) -> String {
        guard !allowRemote, css.range(of: "image-set(", options: .caseInsensitive) != nil else { return css }
        var out = ""
        var from = css.startIndex
        while let found = css.range(of: "image-set(", options: .caseInsensitive, range: from..<css.endIndex) {
            var kept = String(css[from..<found.lowerBound])
            if kept.lowercased().hasSuffix("-webkit-") { kept.removeLast(8) }
            out += kept
            var depth = 1
            var end = found.upperBound
            while end < css.endIndex, depth > 0 {
                if css[end] == "(" { depth += 1 } else if css[end] == ")" { depth -= 1 }
                end = css.index(after: end)
            }
            let inside = css[found.upperBound..<end].lowercased()
            if inside.contains("http") || inside.contains("//") { held += 1 }
            out += "none"
            from = end
        }
        return out + css[from...]
    }
}
