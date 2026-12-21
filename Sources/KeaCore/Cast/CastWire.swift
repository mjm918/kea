import Foundation

/// One message of the Google Cast link, the way Chromecasts and TVs with Google Cast speak it: who sends it,
/// who it is for, the kind of talk (its namespace) and a JSON text.
public struct CastMessage: Equatable, Sendable {
    public var source: String
    public var destination: String
    public var namespace: String
    public var payload: String

    /// Kea's name on the link, and the name of the TV itself (not an app on it).
    public static let sender = "sender-0"
    public static let receiver = "receiver-0"

    public init(source: String = CastMessage.sender, destination: String = CastMessage.receiver, namespace: String, payload: String) {
        self.source = source
        self.destination = destination
        self.namespace = namespace
        self.payload = payload
    }

    /// The bytes on the wire: four bytes of length, then the fields (protobuf).
    public var framed: Data {
        var body = Data([0x08, 0x00])                    // protocol version: CASTV2 1.0
        Self.put(0x12, source, into: &body)
        Self.put(0x1A, destination, into: &body)
        Self.put(0x22, namespace, into: &body)
        body.append(contentsOf: [0x28, 0x00])            // payload type: text
        Self.put(0x32, payload, into: &body)
        let count = UInt32(body.count)
        var out = Data([UInt8(count >> 24), UInt8(count >> 16 & 0xFF), UInt8(count >> 8 & 0xFF), UInt8(count & 0xFF)])
        out.append(body)
        return out
    }

    /// Reads the fields of one message (without the four bytes of length). Nil when the bytes make no sense.
    public init?(body: Data) {
        let bytes = [UInt8](body)
        var at = 0
        var texts: [Int: String] = [:]
        func varint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while at < bytes.count, shift < 64 {
                let byte = bytes[at]
                at += 1
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }
        while at < bytes.count {
            guard let tag = varint() else { return nil }
            let field = Int(tag >> 3)
            switch tag & 7 {
            case 0:
                guard varint() != nil else { return nil }
            case 1:
                at += 8
            case 5:
                at += 4
            case 2:
                guard let length = varint(), length <= UInt64(bytes.count - at) else { return nil }
                let end = at + Int(length)
                // Binary payloads (field 7) are not text: Kea has no use for them.
                if field != 7 { texts[field] = String(decoding: bytes[at..<end], as: UTF8.self) }
                at = end
            default:
                return nil
            }
            guard at <= bytes.count else { return nil }
        }
        guard let source = texts[2], let destination = texts[3], let namespace = texts[4] else { return nil }
        self.init(source: source, destination: destination, namespace: namespace, payload: texts[6] ?? "")
    }

    private static func put(_ tag: UInt8, _ text: String, into data: inout Data) {
        let bytes = Array(text.utf8)
        data.append(tag)
        var count = UInt64(bytes.count)
        repeat {
            var byte = UInt8(count & 0x7F)
            count >>= 7
            if count != 0 { byte |= 0x80 }
            data.append(byte)
        } while count != 0
        data.append(contentsOf: bytes)
    }
}

/// Cuts the stream of bytes from a TV back into messages. Bytes arrive in any sized pieces.
public struct CastFrames: Sendable {
    /// No message of the link comes near this size. A longer one means the other end is not a Cast device.
    public static let largest = 1 << 20
    private var buffer: [UInt8] = []
    /// The stream made no sense. Nothing more is read from it.
    public private(set) var broken = false

    public init() {}

    public mutating func take(_ data: Data) -> [CastMessage] {
        guard !broken else { return [] }
        buffer.append(contentsOf: data)
        var out: [CastMessage] = []
        while buffer.count >= 4 {
            let length = Int(buffer[0]) << 24 | Int(buffer[1]) << 16 | Int(buffer[2]) << 8 | Int(buffer[3])
            guard length <= Self.largest else { broken = true; buffer = []; return out }
            guard buffer.count >= 4 + length else { break }
            if let message = CastMessage(body: Data(buffer[4..<(4 + length)])) { out.append(message) }
            buffer.removeFirst(4 + length)
        }
        return out
    }
}

/// The kinds of talk on the link, and what Kea says in each.
public enum CastTalk {
    public static let connection = "urn:x-cast:com.google.cast.tp.connection"
    public static let heartbeat = "urn:x-cast:com.google.cast.tp.heartbeat"
    public static let receiver = "urn:x-cast:com.google.cast.receiver"
    public static let media = "urn:x-cast:com.google.cast.media"
    /// Google's plain player, on every Cast device: it plays an address it is given.
    public static let player = "CC1AD845"

    public static func text(_ fields: [String: JSONValue]) -> String { JSONValue.object(fields).serialized() }

    public static func connect(to destination: String = CastMessage.receiver) -> CastMessage {
        CastMessage(destination: destination, namespace: connection, payload: text(["type": .string("CONNECT")]))
    }

    public static func close(_ destination: String = CastMessage.receiver) -> CastMessage {
        CastMessage(destination: destination, namespace: connection, payload: text(["type": .string("CLOSE")]))
    }

    public static var ping: CastMessage { CastMessage(namespace: heartbeat, payload: text(["type": .string("PING")])) }
    public static var pong: CastMessage { CastMessage(namespace: heartbeat, payload: text(["type": .string("PONG")])) }

    /// What to load: an address, its kind, and what the TV shows about it.
    public struct Media: Equatable, Sendable {
        public var address: String
        /// "video/mp4", "application/x-mpegURL" (HLS) and the like.
        public var kind: String
        public var live = false
        public var title: String
        public var site: String?
        public var picture: String?
        /// HLS whose pieces are MP4, not MPEG-TS: the player has to be told.
        public var mp4Pieces = false

        public init(address: String, kind: String, live: Bool = false, title: String, site: String? = nil, picture: String? = nil, mp4Pieces: Bool = false) {
            self.address = address; self.kind = kind; self.live = live; self.title = title
            self.site = site; self.picture = picture; self.mp4Pieces = mp4Pieces
        }

        var fields: JSONValue {
            var metadata: [String: JSONValue] = ["metadataType": .number(0), "title": .string(title)]
            if let site { metadata["subtitle"] = .string(site) }
            if let picture { metadata["images"] = .array([.object(["url": .string(picture)])]) }
            var out: [String: JSONValue] = ["contentId": .string(address), "contentType": .string(kind),
                                            "streamType": .string(live ? "LIVE" : "BUFFERED"), "metadata": .object(metadata)]
            if mp4Pieces {
                out["hlsSegmentFormat"] = .string("fmp4")
                out["hlsVideoSegmentFormat"] = .string("fmp4")
            }
            return .object(out)
        }
    }

    /// The LOAD message's fields. The link adds the request number.
    public static func load(_ media: Media, at seconds: Double) -> [String: JSONValue] {
        var fields: [String: JSONValue] = ["type": .string("LOAD"), "media": media.fields, "autoplay": .bool(true)]
        if seconds > 1, !media.live { fields["currentTime"] = .number((seconds * 10).rounded() / 10) }
        return fields
    }

    /// The content type the player wants for an address, from its name. HLS and DASH lists are named; a file
    /// with no telling name counts as MP4, the kind nearly every web video is.
    public static func kind(of url: URL) -> String {
        let name = url.pathExtension.lowercased()
        let query = (url.query ?? "").lowercased()
        switch name {
        case "m3u8", "m3u": return "application/x-mpegURL"
        case "mpd": return "application/dash+xml"
        case "webm": return "video/webm"
        case "mp3": return "audio/mpeg"
        case "m4a", "aac": return "audio/mp4"
        case "ogg", "oga", "ogv": return "video/ogg"
        case "mov": return "video/mp4"
        default:
            if query.contains("m3u8") { return "application/x-mpegURL" }
            if query.contains(".mpd") { return "application/dash+xml" }
            return "video/mp4"
        }
    }
}

/// What a TV says about itself: its volume and the app on show.
public struct CastReceiverStatus: Equatable, Sendable {
    public struct App: Equatable, Sendable {
        public var id: String
        public var name: String
        public var session: String
        /// Where messages for the app go.
        public var transport: String
        /// The TV's own waiting screen, not a real app.
        public var idle: Bool
    }

    public var volume: Double?
    public var muted: Bool?
    public var apps: [App]

    /// Reads a RECEIVER_STATUS message. Nil for any other.
    public init?(_ message: JSONValue) {
        guard message["type"]?.stringValue == "RECEIVER_STATUS", let status = message["status"] else { return nil }
        volume = status["volume"]?["level"]?.doubleValue
        muted = status["volume"]?["muted"]?.boolValue
        apps = (status["applications"]?.arrayValue ?? []).compactMap { app in
            guard let id = app["appId"]?.stringValue, let session = app["sessionId"]?.stringValue,
                  let transport = app["transportId"]?.stringValue else { return nil }
            return App(id: id, name: app["displayName"]?.stringValue ?? "", session: session, transport: transport,
                       idle: app["isIdleScreen"]?.boolValue ?? false)
        }
    }
}

/// What the player on the TV says about the video: playing or not, and how far in.
public struct CastMediaStatus: Equatable, Sendable {
    public enum State: String, Sendable { case playing = "PLAYING", paused = "PAUSED", buffering = "BUFFERING", idle = "IDLE", loading = "LOADING" }

    public var session: Int
    public var state: State
    /// Why it stopped, when idle: FINISHED, ERROR, CANCELLED or INTERRUPTED.
    public var idleReason: String?
    public var position: Double
    public var duration: Double?

    /// Reads the first entry of a MEDIA_STATUS message. Nil for any other, or when it has none.
    public init?(_ message: JSONValue) {
        guard message["type"]?.stringValue == "MEDIA_STATUS", let first = message["status"]?.arrayValue?.first,
              let id = first["mediaSessionId"]?.intValue else { return nil }
        session = id
        state = State(rawValue: first["playerState"]?.stringValue ?? "") ?? .idle
        idleReason = first["idleReason"]?.stringValue
        position = first["currentTime"]?.doubleValue ?? 0
        duration = first["media"]?["duration"]?.doubleValue
    }
}
