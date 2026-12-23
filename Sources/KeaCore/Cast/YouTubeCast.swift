import Foundation

/// Handing a YouTube video to the YouTube app on a TV, the way a phone or Chrome does it: this Mac names the
/// video, and the TV's own app fetches and plays it. Nothing of the video passes through this Mac.
///
/// YouTube publishes none of this. It is what its own apps say to each other, so it can stop working the day
/// YouTube changes it. Nothing here signs in: the TV is told a video's id and where to start, no more.
public enum YouTubeCast {
    /// The YouTube app on a Google Cast TV.
    public static let app = "233637DE"
    /// Where the app on the TV says which screen it is.
    public static let namespace = "urn:x-cast:com.google.youtube.mdx"

    private static let hosts: Set<String> = ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "www.youtube-nocookie.com", "youtu.be"]

    /// The video a YouTube address shows, or nil when it is not a YouTube video page.
    public static func videoID(of url: URL?) -> String? {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), hosts.contains(host) else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        var found: String?
        if host == "youtu.be" {
            found = parts.first
        } else if parts.first == "watch" {
            found = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
        } else if parts.count >= 2, ["shorts", "embed", "live", "v"].contains(parts[0]) {
            found = parts[1]
        }
        guard let id = found, id.count == 11, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return id
    }

    /// True for any page of YouTube.
    public static func isYouTube(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        return hosts.contains(host)
    }

    // MARK: What the TV's app says

    /// The screen's id, from what the app on the TV answers when asked which screen it is.
    public static func screenID(in message: JSONValue) -> String? {
        guard message["type"]?.stringValue == "mdxSessionStatus", let id = message["data"]?["screenId"]?.stringValue, !id.isEmpty else { return nil }
        return id
    }

    /// The question that gets the answer above.
    public static let askScreen = #"{"type":"getMdxSessionStatus"}"#

    // MARK: What YouTube is asked

    public static let tokenAddress = URL(string: "https://www.youtube.com/api/lounge/pairing/get_lounge_token_batch")!

    public static func tokenBody(screen: String) -> String { form([("screen_ids", screen)]) }

    /// The pass for one screen, from YouTube's answer.
    public static func token(in data: Data) -> String? {
        guard let json = try? JSONValue.parse(data),
              let token = json["screens"]?.arrayValue?.first?["loungeToken"]?.stringValue, !token.isEmpty else { return nil }
        return token
    }

    /// A talk with one screen, once it is open.
    public struct Session: Equatable, Sendable {
        public var sid: String
        public var gsession: String

        public init(sid: String, gsession: String) {
            self.sid = sid
            self.gsession = gsession
        }
    }

    /// Where a talk is opened (no session yet), and where things are said in it.
    public static func bindAddress(_ session: Session?, request: Int) -> URL {
        var parts = URLComponents(string: "https://www.youtube.com/api/lounge/bc/bind")!
        var items = [URLQueryItem(name: "RID", value: String(request)), URLQueryItem(name: "VER", value: "8"), URLQueryItem(name: "CVER", value: "1")]
        if let session {
            items.insert(URLQueryItem(name: "gsessionid", value: session.gsession), at: 0)
            items.insert(URLQueryItem(name: "SID", value: session.sid), at: 0)
        }
        parts.queryItems = items
        return parts.url!
    }

    /// Opens a talk as a remote control named Kea.
    /// - Parameter id: any made-up id for this remote, the same for one talk.
    public static func openBody(id: String) -> String {
        form([("device", "REMOTE_CONTROL"), ("id", id), ("name", "Kea"), ("mdx-version", "3"), ("pairing_type", "cast"), ("app", "android-phone-13.14.55")])
    }

    private static let sidPattern = try? NSRegularExpression(pattern: #""c","(.*?)",""#)
    private static let gsessionPattern = try? NSRegularExpression(pattern: #""S","(.*?)"\]"#)

    /// The talk's two ids, from the answer to opening it.
    public static func session(in text: String) -> Session? {
        func first(_ pattern: NSRegularExpression?) -> String? {
            guard let hit = pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), hit.numberOfRanges > 1,
                  let range = Range(hit.range(at: 1), in: text) else { return nil }
            let found = String(text[range])
            return found.isEmpty ? nil : found
        }
        guard let sid = first(sidPattern), let gsession = first(gsessionPattern) else { return nil }
        return Session(sid: sid, gsession: gsession)
    }

    /// Plays one video, from a place in it.
    /// - Parameter said: how many things were said in this talk before.
    public static func playBody(video: String, at seconds: Double, said: Int = 0) -> String {
        form([("count", "1"), ("ofs", String(said)), ("req0__sc", "setPlaylist"), ("req0_videoId", video),
              ("req0_currentTime", String(Int(max(0, seconds)))), ("req0_currentIndex", "-1"), ("req0_audioOnly", "false"), ("req0_listId", "")])
    }

    /// One word to the TV's YouTube: "pause" or "play".
    public static func sayBody(_ word: String, said: Int) -> String {
        form([("count", "1"), ("ofs", String(said)), ("req0__sc", word)])
    }

    private static let playingPattern = try? NSRegularExpression(pattern: #""nowPlaying",\{[^}]*"videoId":"([A-Za-z0-9_\-]{11})""#)

    /// The video the TV's YouTube plays now, from the answer to opening a talk. Nil when it plays none.
    public static func nowPlaying(in text: String) -> String? {
        guard let hit = playingPattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), hit.numberOfRanges > 1,
              let range = Range(hit.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func form(_ fields: [(String, String)]) -> String {
        fields.map { name, value in
            (name.addingPercentEncoding(withAllowedCharacters: safe) ?? name) + "=" + (value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")
        }.joined(separator: "&")
    }
}
