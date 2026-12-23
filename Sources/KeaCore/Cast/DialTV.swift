import Foundation

/// Opening an app on a TV the way phones do it ("DIAL"): the TV runs a small web server on the home network,
/// and a POST to an app's address there starts the app. TVs that are not Chromecasts open YouTube this way.
public enum DialTV {
    /// The question a TV answers with the address of its description. Sent straight to the TV.
    public static let search = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\n"
        + "ST: urn:dial-multiscreen-org:service:dial:1\r\n\r\n"

    /// Whether an address is one of a home or office network, written as plain numbers ("192.168.1.20").
    /// A TV's door is only ever knocked on there: never on a machine out on the internet.
    public static func isHome(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let bytes = parts.compactMap { $0.count <= 3 && $0.allSatisfy({ $0.isASCII && $0.isNumber }) ? UInt8($0) : nil }
        guard bytes.count == 4 else { return false }
        switch (bytes[0], bytes[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        case (100, 64...127): return true
        default: return false
        }
    }

    /// Where the TV's description is, from its answer to the search. Only an http address on the TV itself counts.
    public static func location(in answer: String, host: String) -> URL? {
        for line in answer.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":"), line[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == "location" else { continue }
            return own(String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces), host: host)
        }
        return nil
    }

    /// The folder of the TV's apps, from the Application-URL line of its description's answer.
    public static func apps(from header: String?, host: String) -> URL? {
        guard let header, var url = own(header.trimmingCharacters(in: .whitespaces), host: host) else { return nil }
        if !url.absoluteString.hasSuffix("/") { url = URL(string: url.absoluteString + "/") ?? url }
        return url
    }

    /// How a TV that sleeps says it can be woken: the address of its network card, and how long waking takes.
    public struct Wake: Equatable, Sendable {
        public var card: [UInt8]
        public var seconds: Int

        public init(card: [UInt8], seconds: Int) {
            self.card = card
            self.seconds = seconds
        }
    }

    /// Reads the WAKEUP line of a TV's answer to the search ("WAKEUP: MAC=10:dd:b1:c9:00:e4;Timeout=10").
    public static func wake(in answer: String) -> Wake? {
        for line in answer.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":"), line[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == "wakeup" else { continue }
            var card: [UInt8] = []
            var seconds = 10
            for part in line[line.index(after: colon)...].split(separator: ";") {
                let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard pair.count == 2 else { continue }
                if pair[0].lowercased() == "mac" {
                    let bytes = pair[1].split(whereSeparator: { $0 == ":" || $0 == "-" })
                    card = bytes.count == 6 ? bytes.compactMap { $0.count == 2 ? UInt8($0, radix: 16) : nil } : []
                } else if pair[0].lowercased() == "timeout", let number = Int(pair[1]) {
                    seconds = min(max(number, 1), 60)
                }
            }
            // Six bytes, and the address of one machine: not "nobody" and not "everybody".
            guard card.count == 6, card.contains(where: { $0 != 0 }), card.contains(where: { $0 != 0xFF }), card[0] & 1 == 0 else { return nil }
            return Wake(card: card, seconds: seconds)
        }
        return nil
    }

    /// The packet that wakes a sleeping machine ("Wake-on-LAN"): six bytes of 255, then its card's address 16 times.
    public static func wakePacket(for card: [UInt8]) -> [UInt8] {
        guard card.count == 6 else { return [] }
        return [UInt8](repeating: 0xFF, count: 6) + (0..<16).flatMap { _ in card }
    }

    /// An http address that points at the TV and nowhere else.
    private static func own(_ text: String, host: String) -> URL? {
        guard let url = URL(string: text), url.scheme?.lowercased() == "http", let named = url.host, named == host else { return nil }
        return url
    }

    /// What a TV says about one of its apps.
    public struct App: Equatable, Sendable {
        public var running: Bool
        public var canStop: Bool
        /// The YouTube app's name for this screen, once the app is up.
        public var screen: String?
        /// The part to add to the app's address to reach the running app, to stop it.
        public var run: String

        public init(running: Bool, canStop: Bool, screen: String?, run: String) {
            self.running = running
            self.canStop = canStop
            self.screen = screen
            self.run = run
        }
    }

    private static func first(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let hit = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), hit.numberOfRanges > 1,
              let range = Range(hit.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// Reads the TV's answer about an app. Nil when it is not such an answer.
    public static func app(in xml: String) -> App? {
        guard let state = first(#"<state>\s*([a-z]+)[^<]*</state>"#, in: xml)?.lowercased() else { return nil }
        let screen = first(#"<screenId>\s*([^<\s]+)\s*</screenId>"#, in: xml)
        let run = first(#"<link[^>]*rel="run"[^>]*href="([A-Za-z0-9_\-]{1,40})""#, in: xml) ?? "run"
        return App(running: state == "running", canStop: first(#"allowStop="(true)""#, in: xml) != nil, screen: screen, run: run)
    }

    /// Starts YouTube on one video, at a place in it.
    /// - Parameter code: any made-up id. The app on the TV takes it as the name of this start.
    public static func youTubeBody(code: String, video: String, at seconds: Double) -> String {
        "pairingCode=\(code)&v=\(video)&t=\(Int(max(0, seconds)))"
    }
}
