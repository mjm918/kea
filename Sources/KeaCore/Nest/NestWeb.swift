import CryptoKit
import Foundation

/// A Nest the way a web page shows it: every sum worked out, every drawing a path, every ready-made piece its boxes.
/// The page behind a link only has to put it down. It gets plain data, never markup, so nothing in a Nest can become
/// a part of the page's own code.
public enum NestWeb {
    /// - Parameters:
    ///   - name: the record a picture's file is kept under. A picture without one is not shared.
    ///   - refuses: addresses of websites that do not let another page show them.
    public static func page(_ nest: Nest, name: (String) -> String?, refuses: Set<String> = []) -> JSONValue {
        let numbers = NestBlock.numbers(nest.blocks), lanes = NestGeometry.lanes(nest.arrows)
        var art: [String: JSONValue] = [:]
        for piece in nest.pieces where piece.kind == .sticker && piece.file == nil { if let svg = NestArt.sticker(piece.name) { art[piece.name] = .string(svg) } }
        return .object([
            "v": 1, "title": .string(nest.name), "changed": .number(nest.changed.timeIntervalSince1970.rounded()),
            "blocks": .array(nest.blocks.map { block($0, numbers[$0.id]) }),
            "pieces": .array(nest.pieces.map { piece($0, name: name, refuses: refuses) }),
            "arrows": .array(nest.arrows.map { arrow in
                func end(_ end: NestArrow.End) -> JSONValue { end.piece.map { ["p": .string($0)] } ?? ["b": .string(end.block ?? "")] }
                var out: [String: JSONValue] = ["from": end(arrow.from), "to": end(arrow.to), "ink": .number(Double(arrow.ink)), "head": .bool(arrow.head)]
                if !arrow.text.isEmpty { out["text"] = .string(arrow.text) }
                if let lane = lanes[arrow.id], lane > 0 { out["lane"] = .number(Double(lane)) }
                return .object(out)
            }),
            "art": .object(art),
        ])
    }

    private static func block(_ block: NestBlock, _ number: Int?) -> JSONValue {
        var out: [String: JSONValue] = ["id": .string(block.id), "k": .string(block.kind.rawValue)]
        if !block.runs.isEmpty {
            out["r"] = .array(block.runs.map { run in
                var one: [String: JSONValue] = ["t": .string(run.text)]
                if !run.style.isEmpty { one["s"] = .number(Double(run.style.rawValue)) }
                if let link = run.link, safe(link) { one["l"] = .string(link) }
                return .object(one)
            })
        }
        if block.indent > 0 { out["i"] = .number(Double(block.indent)) }
        if block.done { out["d"] = true }
        if let number { out["n"] = .number(Double(number)) }
        if let piece = block.piece { out["p"] = .string(piece) }
        return .object(out)
    }

    /// Whether a page for browsers says the same as the Nest. Which websites it shows live may differ, not which
    /// address: somebody who may edit could write one that says something else.
    public static func says(_ page: JSONValue, _ nest: Nest, name: (String) -> String) -> Bool {
        let live = Set(nest.pieces.filter { $0.kind == .live }.map(\.url))
        guard var got = page.objectValue, var want = Self.page(nest, name: name, refuses: live).objectValue,
              var pieces = got["pieces"]?.arrayValue, var wanted = want["pieces"]?.arrayValue, pieces.count == wanted.count else { return false }
        for i in pieces.indices {
            guard var one = pieces[i].objectValue, var other = wanted[i].objectValue else { return false }
            if let frame = one.removeValue(forKey: "frame")?.stringValue, frame != other["url"]?.stringValue.flatMap(inside) { return false }
            // A picture that was too big, or gone, is left out.
            if let picture = one.removeValue(forKey: "img"), picture != other["img"] { return false }
            other["img"] = nil
            pieces[i] = .object(one)
            wanted[i] = .object(other)
        }
        got["pieces"] = .array(pieces)
        want["pieces"] = .array(wanted)
        return JSONValue.object(got).serialized() == JSONValue.object(want).serialized()
    }

    /// A link a web page may hold.
    static func safe(_ link: String) -> Bool { ["http", "https", "mailto"].contains(URL(string: link)?.scheme?.lowercased() ?? "") }

    private static func round(_ value: Double) -> JSONValue { .number((value * 100).rounded() / 100) }

    private static func piece(_ piece: NestPiece, name: (String) -> String?, refuses: Set<String>) -> JSONValue {
        var out: [String: JSONValue] = ["id": .string(piece.id), "k": .string(piece.kind.rawValue), "x": round(piece.x), "y": round(piece.y), "w": round(piece.w), "h": round(piece.h)]
        if piece.scale != 1 { out["s"] = .number((piece.scale * 10_000).rounded() / 10_000) }
        if piece.turn != 0 { out["turn"] = round(piece.turn) }
        if piece.look != .plain { out["look"] = .string(piece.look.rawValue) }
        if piece.ink != 0 { out["ink"] = .number(Double(piece.ink)) }
        if !piece.round { out["square"] = true }
        if !piece.shadow { out["flat"] = true }
        if piece.clear { out["clear"] = true }
        if !piece.text.isEmpty { out["text"] = .string(piece.text) }
        let link = safe(piece.url) ? piece.url : ""
        switch piece.kind {
        case .picture, .sticker:
            if let file = piece.file, let record = name(file) { out["img"] = .string(record) } else if piece.kind == .sticker { out["art"] = .string(piece.name) }
            if !piece.title.isEmpty { out["cap"] = .string(piece.title) }
        case .note, .drawing:
            if !piece.title.isEmpty { out["cap"] = .string(piece.title) }
            if piece.kind == .drawing {
                out["paths"] = .array((piece.strokes ?? []).map { ["d": .string(NestPen.path($0)), "ink": .number(Double($0.ink)), "w": round($0.width), "m": .bool($0.marker)] })
            }
        case .live, .area, .link:
            out["host"] = .string(link.isEmpty ? "" : host(link))
            if !piece.title.isEmpty, piece.title != hidden { out["title"] = .string(piece.title) }
            guard !link.isEmpty else { out["held"] = true; break }
            out["url"] = .string(link)
            // A part of a page needs Kea to find it. Other browsers can only show whole pages, and only those that allow it.
            if piece.kind == .live, let inside = inside(link), !refuses.contains(link) { out["frame"] = .string(inside) }
        case .sheet:
            let cells = piece.cells ?? [[""]], values = NestSheet.values(cells), head = NestSheet.hasHead(values)
            out["cols"] = .array(NestSheet.columns(cells, widths: piece.widths).map(round))
            out["rows"] = .array(values.enumerated().map { row, line in
                let sum = cells.indices.contains(row) && cells[row].contains { $0.uppercased().hasPrefix("=SUM(") }
                return .array(line.map { value in
                    var cell: [String: JSONValue] = ["t": .string(NestSheet.show(value))]
                    if case .number = value { cell["n"] = true }
                    if case .problem = value { cell["bad"] = true }
                    if sum || head && row == 0 { cell["b"] = true }
                    return .object(cell)
                })
            })
            if head { out["headed"] = true }
        case .shape:
            let room = NestArt.inside(piece.name)
            out["d"] = .string(NestArt.outline(piece.name, w: piece.w, h: piece.h))
            out["room"] = .array([room.l, room.t, room.r, room.b].map { .number($0) })
        case .ready:
            out["boxes"] = .array(NestReady.layout(piece.name, piece.cells ?? []).boxes.map { box in
                var one: [String: JSONValue] = ["x": round(box.x), "y": round(box.y), "w": round(box.w), "h": round(box.h)]
                switch box.part {
                case .words(let strong, let quiet, let centred):
                    one["k"] = "words"; one["t"] = .string(box.text)
                    if strong { one["b"] = true }
                    if quiet { one["q"] = true }
                    if centred { one["c"] = true }
                case .dot(let on): one["k"] = "dot"; one["on"] = .bool(on)
                case .sign(let on): one["k"] = "sign"; one["on"] = .bool(on)
                case .day: one["k"] = "day"
                case .entry: one["k"] = "entry"
                case .step: one["k"] = "step"
                case .line: one["k"] = "line"
                case .arrow: one["k"] = "arrow"
                case .more: one["k"] = "none"
                }
                return .object(one)
            })
        }
        return .object(out)
    }

    /// The address another browser can show inside the page: only over https. A video's own page refuses that, its
    /// player does not.
    public static func inside(_ address: String) -> String? {
        guard let url = URL(string: address), url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return nil }
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        func player(_ id: String) -> String? {
            guard (6...20).contains(id.count), id.allSatisfy({ $0.isLetter && $0.isASCII || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
            return "https://www.youtube-nocookie.com/embed/\(id)"
        }
        if ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host) {
            if url.path == "/watch" { return parts?.queryItems?.first { $0.name == "v" }?.value.flatMap(player) }
            if url.path.hasPrefix("/shorts/") { return player(url.lastPathComponent) }
        }
        if host == "youtu.be" { return player(url.lastPathComponent) }
        return address
    }

    public static func host(_ address: String) -> String {
        guard let url = URL(string: address), let host = url.host else { return "" }
        let name = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return url.port.map { "\(name):\($0)" } ?? name
    }

    /// What a site's answer says about being shown inside another page.
    public static func refuses(options: String?, policy: String?) -> Bool {
        if let policy {
            for rule in policy.lowercased().split(whereSeparator: { $0 == ";" || $0 == "," }) {
                let words = rule.split(separator: " ")
                guard words.first == "frame-ancestors" else { continue }
                // This rule goes before the older one.
                return !words.dropFirst().contains { $0 == "*" || $0 == "https:" }
            }
        }
        let old = options?.lowercased() ?? ""
        return old.contains("deny") || old.contains("sameorigin") || old.contains("allow-from")
    }

    // MARK: What to think about before sharing

    public enum Risk: Equatable, Sendable {
        /// Only this Mac, or this home, can open it.
        case near
        /// The address itself lets anyone in.
        case key
    }

    /// The addresses in a Nest that should not go out without a word: those that open only here, and those that hold a
    /// key of the user's.
    public static func risks(_ nest: Nest) -> [(piece: String?, address: String, risk: Risk)] {
        var out: [(String?, String, Risk)] = []
        for piece in nest.pieces { if let risk = risk(piece.url) { out.append((piece.id, piece.url, risk)) } }
        for block in nest.blocks { for run in block.runs { if let link = run.link, let risk = risk(link) { out.append((nil, link, risk)) } } }
        // Written out, without being a link.
        func look(_ text: String, _ piece: String?) { for address in addresses(in: text) { if let risk = risk(address) { out.append((piece, address, risk)) } } }
        for block in nest.blocks { look(block.runs.map(\.text).joined(), nil) }
        for piece in nest.pieces {
            look(piece.text, piece.id)
            // A website's own title does not go out: see `quiet`.
            if piece.kind != .live, piece.kind != .area { look(piece.title, piece.id) }
            for row in piece.cells ?? [] { for cell in row { look(cell, piece.id) } }
        }
        for arrow in nest.arrows { look(arrow.text, nil) }
        return out
    }

    private static let written = try? NSRegularExpression(pattern: #"(?:https?|file)://[^\s<>"“”]+"#, options: .caseInsensitive)

    /// The addresses that stand in a text as words.
    static func addresses(in text: String) -> [String] {
        guard text.contains("://"), let written else { return [] }
        return written.matches(in: text, range: NSRange(text.startIndex..., in: text)).flatMap { found -> [String] in
            guard let range = Range(found.range, in: text) else { return [] }
            var address = String(text[range])
            // The end of the sentence is not a part of it.
            while let last = address.last, ".,;:!?)]}'’»".contains(last) { address.removeLast() }
            // One can stand inside another.
            var all = [address]
            while all.count < 8, let more = address.dropFirst().range(of: "(?:https?|file)://", options: [.regularExpression, .caseInsensitive]) {
                address = String(address[more.lowerBound...])
                all.append(address)
            }
            return all
        }
    }

    public static func risk(_ address: String) -> Risk? {
        guard !address.isEmpty, let url = URL(string: address), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "file" { return .near }
        guard ["http", "https"].contains(scheme) else { return nil }
        if parts.user != nil || parts.password != nil { return .key }
        let secret = ["token", "secret", "password", "passwd", "apikey", "api_key", "api-key", "access_key", "accesskey", "auth", "authkey", "session", "sessionid", "sid", "sig", "signature",
                      "jwt", "credential", "x-amz-signature", "x-amz-credential", "x-goog-signature", "code", "otp", "invite", "resourcekey", "key"]
        var items = parts.queryItems ?? []
        // Some put it after the #.
        if let after = parts.fragment, after.contains("="), let more = URLComponents(string: "https://a/?" + after)?.queryItems { items += more }
        for item in items {
            let name = item.name.lowercased(), value = item.value ?? ""
            if value.count >= 6, secret.contains(name) || name.hasSuffix("token") || name.hasSuffix("_key") || name.hasSuffix("secret") || name.hasSuffix("signature") { return .key }
            if looksRandom(value) { return .key }
        }
        return isNear(url) ? .near : nil
    }

    /// Long, with letters and numbers mixed: a key more often than a word.
    private static func looksRandom(_ value: String) -> Bool {
        guard value.count >= 32, value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.~+/=".contains($0)) }) else { return false }
        return value.contains(where: \.isNumber) && value.contains(where: \.isLetter) && !value.contains("/")
    }

    /// An address that means something only on this Mac or in this home.
    public static func isNear(_ url: URL) -> Bool {
        guard var host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty else { return true }
        // "192.168.1.1%2f.example.com" reads as one long name here, and as an address at home once somebody puts it together again.
        guard isPlainHost(host) else { return true }
        // A dot at the end changes nothing about where it leads.
        while host.hasSuffix(".") { host.removeLast() }
        if host == "localhost" || [".localhost", ".local", ".test", ".internal", ".lan", ".home", ".home.arpa"].contains(where: host.hasSuffix) { return true }
        if host.contains(":") {
            // Without the network card some write after it.
            var six = in6_addr()
            guard inet_pton(AF_INET6, String(host.prefix { $0 != "%" }), &six) == 1 else { return true }
            let bytes = withUnsafeBytes(of: &six) { Array($0) }
            // Its own (::1, ::), one that wraps an older number, the link's (fe80::) and the home's (fc00::).
            return bytes[..<10].allSatisfy { $0 == 0 } || bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80 || bytes[0] & 0xFE == 0xFC || bytes[..<4].elementsEqual([0, 0x64, 0xFF, 0x9B])
        }
        // Every way to write a number counts: 127.1, 0x7f.0.0.1 and 2130706433 all lead here.
        var four = in_addr()
        if inet_aton(host, &four) != 0 {
            let n = UInt32(bigEndian: four.s_addr), a = n >> 24, b = n >> 16 & 0xFF
            return a == 127 || a == 10 || a == 0 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b)) || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b)) || a >= 224
        }
        // A bare name: nothing out there has one.
        return !host.contains(".")
    }

    /// A site's name with nothing in it that would mean something else in an address.
    public static func isPlainHost(_ host: String) -> Bool {
        var six = in6_addr()
        if host.contains(":") { return inet_pton(AF_INET6, String(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).prefix { $0 != "%" }), &six) == 1 && !host.contains("/") }
        return !host.isEmpty && !host.contains { "/?#@\\%".contains($0) || $0.isWhitespace }
    }

    /// A file at the top of the site an address is on: only its path is changed, so it is the same site in every case.
    public static func file(_ path: String, onSiteOf url: URL) -> URL? {
        guard let host = url.host, isPlainHost(host), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        (parts.user, parts.password, parts.port, parts.query, parts.fragment) = (nil, nil, nil, nil, nil)
        parts.path = path
        return parts.url.flatMap { $0.host == host ? $0 : nil }
    }

    // MARK: Keeping an address back

    /// Stands where an address was that stays on its owner's Mac.
    public static let hidden = "Not shared"

    /// What tells more than the Nest itself shows: a website's title can name an account ("Inbox (3)"), and a picture or
    /// a note remembers which page it came from.
    private static func quiet(_ piece: NestPiece) -> NestPiece {
        var out = piece
        switch piece.kind {
        case .live, .area: if piece.title != hidden { out.title = "" }
        case .link: break
        default: out.url = ""
        }
        return out
    }

    /// Finds the addresses that stay home where they stand in a text as words, however they are written there.
    private struct Words {
        private let regex: NSRegularExpression?

        init(_ nest: Nest, _ addresses: Set<String>) {
            var ways: Set<String> = [], bare: Set<String> = []
            func add(_ text: String) {
                for one in [text, text.removingPercentEncoding ?? text] where !one.isEmpty {
                    ways.insert(one)
                    // Without its https:// it still tells where.
                    if let start = one.range(of: "://"), one[start.upperBound...].count >= 6 { bare.insert(String(one[start.upperBound...])) }
                }
            }
            addresses.forEach(add)
            for block in nest.blocks { for run in block.runs { if let link = run.link, addresses.contains(link), NestMarkdown.web(run.text) == link { add(run.text.trimmingCharacters(in: .whitespacesAndNewlines)) } } }
            // The longest first: one address can be the beginning of another.
            func any(_ all: Set<String>) -> String { all.sorted { ($0.count, $0) > ($1.count, $1) }.map(NSRegularExpression.escapedPattern).joined(separator: "|") }
            // The words that stand for one count too, so what the owner wrote like that stays apart from what was put there.
            let own = NSRegularExpression.escapedPattern(for: hidden)
            regex = ways.isEmpty ? nil : try? NSRegularExpression(pattern: "(?i:\(any(ways)))" + (bare.isEmpty ? "" : "|(?i:\(any(bare)))") + "|" + own)
        }

        private func places(_ text: String) -> [NSRange] { regex?.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map(\.range) ?? [] }

        func hide(_ text: String) -> String { hide([NestRun(text)]).map(\.text).joined() }

        /// An address can go on from one run into the next, when a part of it is bold.
        func hide(_ runs: [NestRun]) -> [NestRun] {
            let places = places(runs.map(\.text).joined())
            guard !places.isEmpty else { return runs }
            var out: [NestRun] = [], start = 0
            for var run in runs {
                let words = run.text as NSString, end = start + words.length
                var text = "", at = start
                for place in places where place.location < end && place.upperBound > start {
                    if place.location >= at { text += words.substring(with: NSRange(location: at - start, length: place.location - at)) }
                    if place.location >= start { text += hidden }
                    at = min(place.upperBound, end)
                }
                run.text = text + words.substring(from: at - start)
                out.append(run)
                start = end
            }
            return out
        }

        /// What `hide` takes out of these texts, in order.
        func taken(_ texts: [String]) -> [String] { texts.flatMap { text in places(text).map { (text as NSString).substring(with: $0) } } }

        /// Puts the addresses in again, the first where the first was. Texts that hold another number of them stay as they came.
        func put(back own: [String], in texts: [String]) -> [String] {
            var left = taken(own)[...]
            guard !left.isEmpty, texts.reduce(0, { $0 + $1.components(separatedBy: hidden).count - 1 }) == left.count else { return texts }
            return texts.map { text in
                let parts = text.components(separatedBy: hidden)
                return parts.dropFirst().reduce(parts[0]) { $0 + (left.popFirst() ?? hidden) + $1 }
            }
        }

        func put(back own: String, in text: String) -> String { put(back: [own], in: [text])[0] }
    }

    /// The Nest without what is only its owner's, and without some of its addresses. Its owner's copy keeps them: see `restored`.
    public static func holding(_ nest: Nest, back addresses: Set<String>) -> Nest {
        var out = nest
        out.pieces = nest.pieces.map(quiet)
        guard !addresses.isEmpty else { return out }
        let words = Words(nest, addresses)
        for i in out.pieces.indices {
            out.pieces[i].text = words.hide(out.pieces[i].text)
            out.pieces[i].title = words.hide(out.pieces[i].title)
            out.pieces[i].cells = out.pieces[i].cells.map { $0.map { $0.map(words.hide) } }
            guard addresses.contains(out.pieces[i].url) else { continue }
            out.pieces[i].url = ""
            out.pieces[i].title = hidden
            out.pieces[i].mark = nil
        }
        for i in out.arrows.indices { out.arrows[i].text = words.hide(out.arrows[i].text) }
        for i in out.blocks.indices { out.blocks[i].runs = held(out.blocks[i].runs, words, addresses) }
        return out
    }

    /// A line without the addresses that stay home: not where a link leads, and not in its words.
    private static func held(_ runs: [NestRun], _ words: Words, _ addresses: Set<String>) -> [NestRun] {
        words.hide(runs).map { run in
            var run = run
            if let link = run.link, addresses.contains(link) { run.link = nil }
            return run
        }
    }

    /// What came in from the others, with every address that is new here marked as theirs, and so is a part of a page
    /// that shows another part now. The mark is this Mac's own word: what the others say about it does not count, and it
    /// stays when the Nest goes out and comes back.
    /// - Parameter mine: an address of the user's own that they let out.
    public static func marking(_ next: Nest, was local: Nest, mine: (String) -> Bool = { _ in false }) -> Nest {
        let here = Dictionary(local.pieces.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = next
        for i in out.pieces.indices {
            let piece = out.pieces[i]
            guard [.live, .area, .link].contains(piece.kind), !piece.url.isEmpty else { out.pieces[i].foreign = false; continue }
            if let old = here[piece.id], old.url == piece.url, old.kind == piece.kind, old.part == piece.part, old.mark == piece.mark {
                out.pieces[i].foreign = old.foreign
            } else { out.pieces[i].foreign = !mine(piece.url) }
        }
        return out
    }

    /// What came back from the others, with what was kept from them put in again.
    public static func restored(_ shared: Nest, from own: Nest, back addresses: Set<String>) -> Nest {
        var out = shared
        let here = Dictionary(own.pieces.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in out.pieces.indices {
            guard let mine = here[out.pieces[i].id], mine.kind == out.pieces[i].kind else { continue }
            switch mine.kind {
            case .live, .area: if out.pieces[i].title.isEmpty, out.pieces[i].url == mine.url { out.pieces[i].title = mine.title }
            case .link: break
            default: if out.pieces[i].url.isEmpty, out.pieces[i].file == mine.file { out.pieces[i].url = mine.url }
            }
        }
        guard !addresses.isEmpty else { return out }
        for i in out.pieces.indices where out.pieces[i].url.isEmpty && out.pieces[i].title == hidden {
            // Only into the same kind of piece: in another one the page's title would go out with the next change.
            guard let mine = here[out.pieces[i].id], mine.kind == out.pieces[i].kind, addresses.contains(mine.url) else { continue }
            out.pieces[i].url = mine.url
            out.pieces[i].title = mine.title
            out.pieces[i].mark = mine.mark
        }
        let words = Words(own, addresses)
        for i in out.pieces.indices {
            guard let mine = here[out.pieces[i].id] else { continue }
            out.pieces[i].text = words.put(back: mine.text, in: out.pieces[i].text)
            if out.pieces[i].title != mine.title { out.pieces[i].title = words.put(back: mine.title, in: out.pieces[i].title) }
            guard let cells = out.pieces[i].cells, let old = mine.cells else { continue }
            var flat = words.put(back: old.flatMap { $0 }, in: cells.flatMap { $0 })[...]
            out.pieces[i].cells = cells.map { row in row.map { _ in flat.removeFirst() } }
        }
        for i in out.arrows.indices { if let mine = own.arrows.first(where: { $0.id == out.arrows[i].id }) { out.arrows[i].text = words.put(back: mine.text, in: out.arrows[i].text) } }
        let lines = Dictionary(own.blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in out.blocks.indices {
            guard let mine = lines[out.blocks[i].id] else { continue }
            let bare = held(mine.runs, words, addresses)
            guard bare != mine.runs else { continue }
            // A line nobody touched gets its links back. One that was written in anew keeps its new words, with the
            // addresses that stood in it.
            if NestRun.joined(bare) == NestRun.joined(out.blocks[i].runs) { out.blocks[i].runs = mine.runs; continue }
            let texts = words.put(back: [mine.runs.map(\.text).joined()], in: out.blocks[i].runs.map(\.text))
            for j in texts.indices { out.blocks[i].runs[j].text = texts[j] }
        }
        return out
    }
}
